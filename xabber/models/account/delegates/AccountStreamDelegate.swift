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
import XMPPFramework
import UserNotifications
import Alamofire
import CocoaAsyncSocket

/// The framework's registration callbacks omit their sender. A per-attempt
/// delegate captures the actual raw stream instead of substituting whatever
/// stream happens to be Account.xmppStream when an asynchronous callback runs.
internal final class DevicesRegistrationStreamDelegate: NSObject, XMPPStreamDelegate {
    private weak var account: Account?
    internal weak var stream: XMPPStream?
    private let authenticationGeneration: UInt64

    init(account: Account, stream: XMPPStream, authenticationGeneration: UInt64) {
        self.account = account
        self.stream = stream
        self.authenticationGeneration = authenticationGeneration
        super.init()
    }

    func xmppStreamRequestDeviceRegistration(_ elementId: String) {
        guard let account, let stream, stream === account.xmppStream else { return }
        account.logConnectionDiagnostics(event: "device_registration_requested", details: ["id": elementId])
        account.devices.beginDeviceRegistration(on: stream, requestID: elementId,
            authenticationGeneration: authenticationGeneration)
    }

    func xmppStreamResponseDeviceRegistration(_ iq: XMPPIQ) {
        guard let account, let stream, stream === account.xmppStream else { return }
        // Registration frames contain credentials and are never diagnostic XML.
        account.logConnectionDiagnostics(event: "device_registration_response",
            details: ["id": iq.elementID ?? "none", "type": iq.type ?? "none"])
        _ = account.devices.acceptDeviceRegistration(iq, on: stream,
            authenticationGeneration: authenticationGeneration)
    }
}

extension Account: XMPPStreamDelegate {

    private func streamErrorName(_ error: DDXMLElement) -> String {
        if let errorName = error
            .elements(forXmlns: "urn:ietf:params:xml:ns:xmpp-streams")
            .filter({ $0.name != "text" })
            .first?
            .name {
            return errorName
        }
        if let errorName = error
            .elements(forXmlns: "urn:ietf:params:xml:ns:xmpp-sasl")
            .filter({ $0.name != "text" })
            .first?
            .name {
            return errorName
        }
        return error.name ?? "unknown"
    }

    private func disconnectErrorDescription(_ error: Error?) -> String {
        guard let error = error else { return "none" }
        let nsError = error as NSError
        return "\(nsError.domain):\(nsError.code):\(nsError.localizedDescription)"
    }

    func xmppStreamWillConnect(_ sender: XMPPStream) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream willConnect jid=\(self.jid)")
            return
        }
        DDLogDebug("primary stream willConnect jid=\(self.jid) resource=\(sender.myJID?.resource ?? "none") hostPresent=\(sender.hostName?.isEmpty == false) port=\(sender.hostPort) phase=\(self.connectionGate.snapshot().phase.rawValue)")
        self.logConnectionDiagnostics(
            event: "tcp_will_connect",
            details: [
                "resource": sender.myJID?.resource ?? "none",
                "hostPresent": sender.hostName?.isEmpty == false,
                "host": sender.hostName ?? "jid-domain",
                "port": sender.hostPort
            ]
        )
    }

    func xmppStream(_ sender: XMPPStream, socketDidConnect socket: GCDAsyncSocket) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream socketDidConnect jid=\(self.jid)")
            return
        }
        self.logConnectionDiagnostics(
            event: "tcp_socket_connected",
            details: [
                "connectedHost": socket.connectedHost ?? "unknown",
                "connectedPort": socket.connectedPort
            ]
        )
    }

    func xmppStreamDidStartNegotiation(_ sender: XMPPStream) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream startNegotiation jid=\(self.jid)")
            return
        }
        self.logConnectionDiagnostics(event: "xmpp_negotiation_started")
    }

    func xmppStreamDidSecure(_ sender: XMPPStream) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream didSecure jid=\(self.jid)")
            return
        }
        self.logConnectionDiagnostics(event: "tls_secure")
    }

    func xmppStreamDidConnect(_ stream: XMPPStream) {
        guard stream === self.xmppStream else {
            DDLogDebug("ignore stale primary stream didConnect jid=\(self.jid)")
            return
        }
        DDLogDebug("primary stream didConnect jid=\(self.jid) resource=\(stream.myJID?.resource ?? "none") phase=\(self.connectionGate.snapshot().phase.rawValue)")
        self.logConnectionDiagnostics(
            event: "xmpp_stream_connected",
            details: ["resource": stream.myJID?.resource ?? "none"]
        )
        AccountManager.shared.changeNewUserState(for: self.jid, to: .startConnection)
        func reconnect(_ error: Error) {
            self.logConnectionDiagnostics(event: "authentication_start_failed", error: error)
            self.statusMessage.accept(L10n.text("account_state_offline", fallback: "Offline"))
            self.connectionGate.markFailed()
            self.scheduleConnectRetry(after: 3, trigger: .timeoutRetry, attemptID: nil)
            AccountManager.shared.changeNewUserState(for: self.jid, to: .failure(error.localizedDescription))
        }
        
        func requireReauthentication(
            kind: CredentialsManager.Storage.Kind,
            reason: AccountAuthenticationSafetyDiagnostic.Reason
        ) {
            let event: AccountAuthenticationSafetyEvent = reason == .locallyInvalidatedCredential
                ? .locallyInvalidatedCredential(kind: kind)
                : .missingLocalCredential(kind: kind)
            let disposition = AccountAuthenticationSafetyPolicy.disposition(for: event)
            DDLogInfo(
                AccountAuthenticationSafetyDiagnostic(
                    source: .localCredential,
                    reason: reason,
                    credentialKind: kind,
                    counterReserved: false
                ).line
            )
            self.statusMessage.accept(disposition.userMessage)
            self.connectionGate.markFailed()
            AccountManager.shared.changeNewUserState(
                for: self.jid,
                to: .failure(disposition.userMessage)
            )
            self.tokenShouldUpdate()
        }
        cancelDelayedConnectTimer()
        self.authenticationCounterTracker.authenticationDidFail()
        self.devices.beginAuthentication(on: stream)
        self.installDevicesRegistrationDelegate(on: stream)
        self.connectionGate.markAuthenticating()
        self.sendReadiness.markAuthenticating()
//        DispatchQueue.main.async {
//            ToastPresenter(message: "Stream connected").present(animated: true)
//        }
        let creditionalsItem = CredentialsManager.shared.getItem(for: self.jid)
        switch creditionalsItem.kind {
        case .password:
            self.logConnectionDiagnostics(
                event: "authentication_branch_selected",
                details: [
                    "credentialKind": "password",
                    "supportsHOTP": stream.supportsHOTPAuthentication,
                    "supportsOCRA": stream.supportsOCRAAuthentication,
                    "supportsXToken": stream.supportsXTokenAuthentication
                ]
            )
            do {
                if let password = creditionalsItem.creditionalString {
                    if stream.supportsOCRAAuthentication || stream.supportsHOTPAuthentication {
                        if let secret = creditionalsItem.getSecret() {
//                            if let deviceId = self.devices.deviceId {
//                                stream.xabberDeviceId = deviceId
//                            }
                            stream.xabberDeviceSecret = secret
                        }
                        stream.shouldRegisterDevice = true
                        stream.shouldRequestXToken = false
                    } else if stream.supportsXTokenAuthentication {
                        stream.shouldRequestXToken = true
                        stream.shouldRegisterDevice = false
                    } else {
                        stream.shouldRequestXToken = false
                        stream.shouldRegisterDevice = false
                    }
                    try stream.authenticate(withPassword: password)
                    AccountManager.shared.changeNewUserState(for: self.jid, to: .connect)
                } else {
                    requireReauthentication(
                        kind: .password,
                        reason: .missingLocalCredential
                    )
                }
            } catch {
                reconnect(error)
            }
            break
        case .token:
            self.logConnectionDiagnostics(
                event: "authentication_branch_selected",
                details: ["credentialKind": "token"]
            )
            creditionalsItem.use {
                [unowned self] (isInvalidated, item) in
                if isInvalidated {
                    item.release(.authFailedRecoverable)
                    requireReauthentication(
                        kind: .token,
                        reason: .locallyInvalidatedCredential
                    )
                    return
                }
                do {
                    switch try XMPPStoredCredentialAuthenticator.authenticate(
                        stream: stream,
                        storage: item,
                        ownerJID: self.jid,
                        counterTracker: self.authenticationCounterTracker
                    ) {
                    case .started:
                        AccountManager.shared.changeNewUserState(for: self.jid, to: .connect)
                    case .missingCredential:
                        item.release(.authFailedRecoverable)
                        requireReauthentication(
                            kind: .token,
                            reason: .missingLocalCredential
                        )
                    }
                } catch {
                    self.authenticationCounterTracker.authenticationDidFail()
                    item.release(.authFailedRecoverable)
                    reconnect(error)
                }
            }
            break
        case .secret:
            self.logConnectionDiagnostics(
                event: "authentication_branch_selected",
                details: ["credentialKind": "secret"]
            )
            creditionalsItem.use {
                [unowned self] (isInvalidated, item) in
                if isInvalidated {
                    item.release(.authFailedRecoverable)
                    requireReauthentication(
                        kind: .secret,
                        reason: .locallyInvalidatedCredential
                    )
                    return
                }
                do {
//                    DispatchQueue.main.async {
//                        ToastPresenter(message: "Stream try get secret").present(animated: true)
//                    }
                    switch try XMPPStoredCredentialAuthenticator.authenticate(
                        stream: stream,
                        storage: item,
                        ownerJID: self.jid,
                        counterTracker: self.authenticationCounterTracker
                    ) {
                    case .started:
                        AccountManager.shared.changeNewUserState(for: self.jid, to: .connect)
//                        DispatchQueue.main.async {
//                            ToastPresenter(message: "Stream try auth").present(animated: true)
//                        }
                    case .missingCredential:
                        item.release(.authFailedRecoverable)
                        requireReauthentication(
                            kind: .secret,
                            reason: .missingLocalCredential
                        )
//                        DispatchQueue.main.async {
//                            ToastPresenter(message: "Stream invalidated").present(animated: true)
//                        }
                    }
                } catch {
                    self.authenticationCounterTracker.authenticationDidFail()
                    item.release(.authFailedRecoverable)
                    reconnect(error)
//                    DispatchQueue.main.async {
//                        ToastPresenter(message: "Stream try reconnect").present(animated: true)
//                    }
                }
            }
            
        }
    }

    func xmppStreamConnectDidTimeout(_ sender: XMPPStream) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream timeout jid=\(self.jid)")
            return
        }
        DDLogDebug("primary stream connect timeout jid=\(self.jid) phase=\(self.connectionGate.snapshot().phase.rawValue)")
        self.logConnectionDiagnostics(event: "tcp_connect_timeout")
        self.handleConnectTimeout()
    }

    func xmppStreamDidAuthenticate(_ sender: XMPPStream) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream didAuthenticate jid=\(self.jid)")
            return
        }
        DispatchQueue.main.async { XabberAccountManager.shared.recoverAuthorization(for: self.jid) }
        self.noteAuthenticatedArchiveIngressStream(sender)
        DDLogDebug("primary stream didAuthenticate jid=\(self.jid) resource=\(sender.myJID?.resource ?? "none") phase=\(self.connectionGate.snapshot().phase.rawValue)")
        self.logConnectionDiagnostics(
            event: "authentication_succeeded",
            details: ["resource": sender.myJID?.resource ?? "none"]
        )
        var resumedStanzaIds: NSArray?
        var resumeResponse: DDXMLElement?
        let didResume = self.sm.didResume(withAckedStanzaIds: &resumedStanzaIds, serverResponse: &resumeResponse)
        let usedCheckpoint = didResume && self.sm.didResumeFromCheckpoint
        let resumedCurrentStream = self.consumeSameProcessSMCheckpointMarker()
        let restoredSMCheckpoint = usedCheckpoint && !resumedCurrentStream
        if !didResume {
            // Also retire the old record when the server skipped custom binding.
            PrimaryStreamManagementCheckpointStore.shared.invalidate(forOwner: jid)
            // A new session will receive fresh presence. Drop the previous
            // session's resources before its stanzas reach this account queue.
            self.presences.resetResourcesForNewSession(
                keepingCurrentResource: sender.myJID?.resource ?? self.resource
            )
        }
        self.logConnectionDiagnostics(
            event: didResume ? "stream_management_resume_succeeded" : "stream_management_resume_not_used",
            details: [
                "ackedCount": resumedStanzaIds?.count ?? 0,
                "response": resumeResponse?.name ?? "none",
                "restoredCheckpoint": usedCheckpoint,
                "coldResume": restoredSMCheckpoint
            ]
        )
        // Capture the UUID actually used by this successful OCRA attempt, or
        // the exact acknowledged pre-bind registration, before clearing the
        // authentication counter reservation. Cached device UUID is no proof.
        let authenticatedDeviceID = self.authenticationCounterTracker.pendingDevicesDeviceID
            ?? self.devices.registeredDeviceID(on: sender)
        self.devices.recordAuthenticatedSession(on: sender, deviceID: authenticatedDeviceID,
            didResume: didResume && !restoredSMCheckpoint,
            legacyHOTP: self.authenticationCounterTracker.pendingUsesLegacyHOTP)
        self.syncManager.prepareForAuthenticatedStream(didResume: didResume, restoredCheckpoint: restoredSMCheckpoint)
        self.primaryStreamAckRequestCoordinator.reset()
        let ackedIds = (resumedStanzaIds as? [Any])?.compactMap { $0 as? String } ?? []
        if didResume {
            self.omemo.acknowledgePreparedOMEMO2Transports(ackedIds)
            let evidence = self.primaryStreamStanzaTracker.noteResumeSucceededWithTransmissionEvidence(ackedIds: ackedIds)
            self.persistAcknowledgedDisplayedMarkers(evidence)
        } else {
            self.omemo.preparedOMEMO2TransportDidDisconnect(canResume: false)
            _ = self.primaryStreamStanzaTracker.noteResumeFailedOrFullReconnect()
        }
        self.cancelDelayedConnectTimer()
        self.connectionGate.markPostAuthSetup()
        self.connectionResilience.streamDidLeaveBinding(reason: "authenticated")
        self.logConnectionDiagnostics(event: "post_auth_setup_started")
        self.didAuthenticate(restoredSMCheckpoint: restoredSMCheckpoint)
        if let resource = sender.myJID?.resource {
            self.devices.updateMyDevice(resource: resource)
        }
        let credentialsItem = CredentialsManager.shared.getItem(for: self.jid)
        self.authenticationCounterTracker.authenticationDidSucceed(using: credentialsItem)
        credentialsItem.release(.authSucceeded)
        AccountManager.shared.markAsAuthencticated(jid: self.jid)
        AccountManager.shared.changeNewUserState(for: self.jid, to: .auth)
        PushNotificationsManager.setAccountStateForPush(jid: self.jid, active: true)
        
    }

    
    func xmppStreamDidReceive(_ sender: XMPPStream, streamFeatures features: DDXMLElement) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream features jid=\(self.jid)")
            return
        }
        let hasStartTLS = features.element(forName: "starttls", xmlns: "urn:ietf:params:xml:ns:xmpp-tls") != nil
        let hasBind = features.element(forName: "bind", xmlns: "urn:ietf:params:xml:ns:xmpp-bind") != nil
        let hasDevices = features.element(forName: "devices", xmlns: devices.getPrimaryNamespace()) != nil
        DDLogDebug("primary stream features jid=\(self.jid) startTLS=\(hasStartTLS) bind=\(hasBind) devices=\(hasDevices)")
        self.logConnectionDiagnostics(
            event: "xmpp_stream_features",
            details: [
                "startTLS": hasStartTLS,
                "bind": hasBind,
                "devices": hasDevices
            ]
        )
        if hasStartTLS {
            self.connectionGate.markTLSNegotiating()
            self.sendReadiness.markTLSNegotiating()
            self.logConnectionDiagnostics(
                event: "starttls_required_detected",
                details: [
                    "startTLSPolicy": sender.startTLSPolicy.rawValue
                ]
            )
            self.beginStartTLSDiagnosticsWatch()
            self.logConnectionDiagnostics(event: "tls_negotiation_required")
        }
        if hasBind {
            self.connectionGate.markBinding()
            self.sendReadiness.markBinding()
            self.logConnectionDiagnostics(event: "resource_binding_available")
            self.connectionResilience.streamDidEnterBinding()
        }
        syncManager.checkAvailability(features)
        devices.setAvailable(features)
    }
    
    
    
    func xmppStream(_ sender: XMPPStream, alternativeResourceForConflictingResource conflictingResource: String) -> String? {
        return "\(conflictingResource)_\(UUID().uuidString)"
    }
    
    func xmppStream(_ sender: XMPPStream, didNotAuthenticate error: DDXMLElement) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream auth failure jid=\(self.jid)")
            return
        }
        DDLogDebug("primary stream didNotAuthenticate jid=\(self.jid) error=\(self.streamErrorName(error)) phase=\(self.connectionGate.snapshot().phase.rawValue)")
        self.devices.clearSession()
        self.logConnectionDiagnostics(
            event: "authentication_failed",
            details: ["streamError": self.streamErrorName(error)]
        )
        self.didReceiveError(error)
        self.connectionResilience.streamDidLeaveBinding(reason: "authentication-failed")
        self.sendReadiness.markStreamError(self.streamErrorName(error))
    }
    
    func xmppStreamWasTold(toDisconnect sender: XMPPStream) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream told-to-disconnect jid=\(self.jid)")
            return
        }
        DDLogDebug("primary stream toldToDisconnect jid=\(self.jid) phase=\(self.connectionGate.snapshot().phase.rawValue)")
        self.logConnectionDiagnostics(event: "disconnect_told")
//        self.statusMessage.accept("Disconnect")
        self.cancelDelayedConnectTimer()
        self.statusMessage.accept(L10n.text("account_state_offline", fallback: "Offline"))
        self.statusState.accept(.offline)
        self.resetConfigs()
        self.carbonsEnabled = false
        AccountStreamDisconnectLifecyclePolicy.apply(.toldToDisconnect, to: self.connectionGate)
        let cause = self.pendingDisconnectContext.cause ?? .serverStreamError
        self.sendReadiness.markDisconnected(cause: cause)
        self.sendCoordinator.streamDidDisconnect(canResume: self.sm.canResumeStream())
        self.logConnectionDiagnostics(
            event: "disconnect_told_waiting_for_terminal_callback",
            details: ["cause": cause.rawValue]
        )
    }
    
    func xmppStream(_ sender: XMPPStream, didReceiveError error: DDXMLElement) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream error jid=\(self.jid)")
            return
        }
        DDLogDebug("primary stream received error jid=\(self.jid) error=\(self.streamErrorName(error)) phase=\(self.connectionGate.snapshot().phase.rawValue)")
        self.logConnectionDiagnostics(
            event: "xmpp_stream_error",
            details: ["streamError": self.streamErrorName(error)]
        )
        self.didReceiveError(error)
        self.connectionResilience.streamDidLeaveBinding(reason: "stream-error")
        self.sendReadiness.markStreamError(self.streamErrorName(error))
    }

    func xmppStream(_ sender: XMPPStream, didSendCustomElement element: DDXMLElement) {
        guard sender === self.xmppStream else { return }
        self.logConnectionDiagnostics(
            event: "stanza_send_custom",
            details: ["element": element.localName ?? "unknown"]
        )
    }

    func xmppStream(_ sender: XMPPStream, didReceiveCustomElement element: DDXMLElement) {
        guard sender === self.xmppStream,
              element.localName == "a" || element.localName == "r",
              let namespace = element.uri,
              namespace == "urn:xmpp:sm:3" || namespace == "urn:xmpp:sm:2" else {
            return
        }
        self.logConnectionDiagnostics(
            event: "stanza_receive_custom",
            details: ["element": element.localName ?? "unknown"]
        )
        if element.localName == "a" {
            self.primaryStreamAckRequestCoordinator.noteRawAck()
            self.connectionResilience.noteStreamManagementAck()
        }
    }
    
    func xmppStreamDidDisconnect(_ sender: XMPPStream, withError error: Error?) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream disconnect jid=\(self.jid)")
            return
        }
        self.noteDisconnectedArchiveIngressStream(sender)
        PrivacyProxyClient.shared.streamDidDisconnect(sender, owner: self.jid)
        self.cancelPendingGracefulDisconnect()
        DDLogDebug("primary stream didDisconnect jid=\(self.jid) error=\(self.disconnectErrorDescription(error)) phase=\(self.connectionGate.snapshot().phase.rawValue)")
        self.cancelStartupTrafficOrdering()
        self.logConnectionDiagnostics(
            event: "tcp_disconnected",
            details: ["disconnectError": self.disconnectErrorDescription(error)],
            error: error
        )
        self.cancelDelayedConnectTimer()
        self.notifications.invalidateNotificationSyncSession()
        self.botWebAppSendPermits.clear()
        self.botCallbackSendPermits.clear()
        self.botCallbackAnswers.clear()
        self.botWebAppLaunches.clear(owner: jid)
        self.botCatalog.reset()
        self.disco.clearBotDiscoveryRequests()
        self.push.clearSession()
        self.messageSchedule.clearSession()
        if sender === self.xmppStream { self.msgDeleteManager.clearSession() }
        self.contactLastActivity.clearSession()
        self.vcards.clearSession()
        self.avatarManager.clearSession()
        self.omemo.clearSession()
        let scheduler = self.xmppTaskScheduler
        scheduler.reset()
        _ = self.mam.publishPendingArchiveRequestFailures(
            streamKind: .primary,
            reason: .uiActionDisconnect,
            errorDescription: self.disconnectErrorDescription(error)
        )
        self.disco.cancelCloudDiscoveryForDisconnect()
        self.disconnectCanonicalGroupTransport()
        self.cloudStorage.markAvailabilityRetryableFailure(stage: .disconnected)
        CredentialsManager.shared.getItem(for: self.jid).release(.authFailedRecoverable)
        self.statusState.accept(.offline)
        self.statusMessage.accept(L10n.text("account_state_offline", fallback: "Offline"))
        if let nserror = error as? NSError {
            if ["kCFStreamErrorDomainNetServices", "kCFStreamErrorDomainNetDB"].contains(nserror.domain) {
                AccountManager.shared.changeNewUserState(for: self.jid, to: .failure(L10n.text("account__connection__server_not_found", fallback: "Server not found")))
            }
        }
        AccountStreamDisconnectLifecyclePolicy.apply(.didDisconnect, to: self.connectionGate)
        AccountManager.shared.markAsNotConnecting(
            jid: self.jid,
            reason: "stream_disconnect",
            clearAuthentication: true
        )
        let disconnect = self.pendingDisconnectContext.consume(defaultCause: .accidentalSocket)
        self.sendReadiness.markDisconnected(cause: disconnect.cause)
        self.sendCoordinator.streamDidDisconnect(canResume: self.sm.canResumeStream())
        self.primaryStreamStanzaTracker.noteStreamDidDisconnect(canResume: self.sm.canResumeStream())
        self.omemo.preparedOMEMO2TransportDidDisconnect(canResume: self.sm.canResumeStream())
        self.primaryStreamAckRequestCoordinator.reset()
        self.roster.clearInitialRosterSession()
        self.syncManager.suspendInitialPresenceUntilAuthenticatedStream()
        self.connectionResilience.streamDidDisconnect(
            cause: disconnect.cause,
            reconnectAlreadyScheduled: disconnect.reconnectAlreadyScheduled
        )
    }

    func xmppStream(_ sender: XMPPStream, willSend iq: XMPPIQ) -> XMPPIQ? {
        guard sender === self.xmppStream else {
            guard XMPPMessageScheduleManager.isRequest(iq) else { return iq }
            self.messageSchedule.outgoingIQWasBlocked(iq)
            return nil
        }
        guard self.preparePrimaryStreamStanzaForSend(iq, finalDelegate: true) else { return nil }
        self.omemo.queuePreparedOMEMO2Transport(iq, finalDelegate: true)
        return iq
    }
    
    func xmppStream(_ sender: XMPPStream, didSend iq: XMPPIQ) {
        if sender === self.xmppStream {
            self.push.didSend(iq, xmppStream: sender)
        }
        self.notePrimaryStreamStanzaDidSend(iq, fromPrimaryStream: sender === self.xmppStream)
        self.logConnectionDiagnostics(
            event: "stanza_send_iq",
            details: [
                "id": iq.elementID ?? "none",
                "type": iq.type ?? "none",
                "to": iq.to?.bare ?? "none",
                "from": iq.from?.bare ?? "none"
            ]
        )
        if SettingManager.logEnabled {
            DDLogInfo("S. IQ: to \(iq.to?.bare ?? "none"), from \(iq.from?.bare ?? "none"), type \(iq.element(forName: "query")?.xmlns() ?? iq.children?.first?.name ?? "none")")
        }
    }

    func xmppStream(_ sender: XMPPStream, didReceive iq: XMPPIQ) -> Bool {
        if sender === self.xmppStream && sender.isAuthenticated,
           self.botCatalog.receive(iq: iq, from: sender) {
            return true
        }
        if sender === self.xmppStream && sender.isAuthenticated {
            self.disco.observeBotIdentity(iq)
        }
        if sender === self.xmppStream, !self.messageSchedule.rejectsTrackedReplyAuthority(iq),
           let correlated = self.primaryStreamStanzaTracker.noteIQResponse(
            stanzaId: iq.elementID,
            type: iq.type
        ) {
            self.logConnectionDiagnostics(
                event: "primary_stream_iq_response_correlated",
                details: [
                    "id": correlated.stanzaId,
                    "type": iq.type ?? "none"
                ]
            )
        }
        self.logConnectionDiagnostics(
            event: "stanza_receive_iq",
            details: [
                "id": iq.elementID ?? "none",
                "type": iq.type ?? "none",
                "to": iq.to?.bare ?? "none",
                "from": iq.from?.bare ?? "none"
            ]
        )
        let isTrackedPingResult = self.ping.isTrackedResult(iq)
        if !isTrackedPingResult {
            self.connectionResilience.noteInboundActivity("iq")
        }
        if sender === self.xmppStream, sender.isAuthenticated, self.contactLastActivity.read(iq, from: sender) {
            return true
        }
        let didRouteCanonicalGroupIQ: Bool
        do {
            didRouteCanonicalGroupIQ = try self.groupchatService.receive(iq)
        } catch {
            DDLogError("Canonical group IQ routing failed: \(error)")
            didRouteCanonicalGroupIQ = true
        }
        switch true {
            case didRouteCanonicalGroupIQ: break
            case self.syncManager.read(withIQ: iq, sourceStream: sender):
                AccountManager.shared.markAsConnected(jid: jid)
                _ = self.syncManager.checkNextPage(sender, in: iq)
                break
            case self.avatarManager.read(withIQ: iq): break
            case self.avatarUploader.read(withIQ: iq): break
            case self.roster.read(withIQ: iq): break
            case self.mam.read(sender, withIQ: iq):
                self.messages.scheduleQueuedMessagesDrainWithoutWaiting()
                break
            case sender === self.xmppStream && self.push.read(withIQ: iq):
                break
            case self.omemo.read(withIQ: iq, on: sender): break
            case self.devices.read(withIQ: iq, on: sender):
                self.omemo.checkInfo()
                break
            case sender === self.xmppStream && PrivacyProxyClient.shared.read(iq, from: sender, owner: self.jid): break
            case XabberAccountManager.shared.read(sender, with: iq): break
            case self.cloudStorage.read(withIQ: iq): break
            case self.xTokens.read(withIQ: iq): break
            case self.blocked.read(withIQ: iq): break
            case self.msgDeleteManager.read(withIQ: iq, sourceStream: sender): break
            case sender === self.xmppStream && sender.isAuthenticated && self.messageSchedule.read(withIQ: iq): break
            case self.vcards.read(withIQ: iq):
                _ = self.avatarManager.readFromVcard(iq)
                break
            case self.ping.read(withIQ: iq):
                if isTrackedPingResult {
                    self.connectionResilience.notePingResult(success: true)
                }
                break
            case self.disco.read(withIQ: iq):
                AccountManager.shared.markAsConnected(jid: jid)
                break
            case self.notifications.read(withIQ: iq): break
            case self.x509Manager.read(withIQ: iq): break
            case self.trustSharingManager.read(withIQ: iq): break
            default: return false
        }
        return true
    }
    
    func xmppStream(_ sender: XMPPStream, didReceive presence: XMPPPresence) {
        guard sender === self.xmppStream else { return }
        self.logConnectionDiagnostics(
            event: "stanza_receive_presence",
            details: [
                "id": presence.elementID ?? "none",
                "type": presence.type ?? "available",
                "to": presence.to?.bare ?? "none",
                "from": presence.from?.bare ?? "none"
            ]
        )
        self.connectionResilience.noteInboundActivity("presence")
        if presence.from?.bare == sender.myJID?.bare {
            _ = self.devices.read(withPresence: presence, commitTransaction: true)
        }
        if self.routeCanonicalGroupPresence(presence) {
            return
        }
        if sender.isAuthenticated {
            self.presences.observeBotPresence(presence)
        }
        if self.presences.read(withPresence: presence) {
            if let from = presence.from, from.resource != nil, from.bare != jid,
               presence.type == nil || presence.type == "available" {
                self.contactLastActivity.contactBecameAvailable(from.bare)
            }
            return
        }
        if SettingManager.logEnabled {
            DDLogInfo("R. presence: to \(presence.to?.bare ?? "none"), from \(presence.from?.bare ?? "none")")
        }
    }
    
    func xmppStream(_ sender: XMPPStream, willSend presence: XMPPPresence) -> XMPPPresence? {
        guard sender === self.xmppStream else { return presence }
        let scope = [
            presence.type ?? "available",
            presence.to?.bare ?? "broadcast"
        ].joined(separator: ":")
        return self.preparePrimaryStreamStanzaForSend(
            presence,
            replayPolicy: .latestPresence(scope: scope)
        ) ? presence : nil
    }

    func xmppStream(_ sender: XMPPStream, didSend presence: XMPPPresence) {
        guard sender === self.xmppStream else { return }
        self.notePrimaryStreamStanzaDidSend(presence, fromPrimaryStream: sender === self.xmppStream)
        self.logConnectionDiagnostics(
            event: "stanza_send_presence",
            details: [
                "id": presence.elementID ?? "none",
                "type": presence.type ?? "available",
                "to": presence.to?.bare ?? "none",
                "from": presence.from?.bare ?? "none"
            ]
        )
        //self.presences.read(outgoingPresence: presence)
        if SettingManager.logEnabled {
            DDLogInfo("S. presence: to \(presence.to?.bare ?? "none"), from \(presence.from?.bare ?? "none")")
        }
        self.gracefulDisconnectPresenceCompleted(presence, stream: sender, sent: true)
        self.startupPresenceDidSend(presence)
    }
    
    func xmppStream(_ sender: XMPPStream, willReceive message: XMPPMessage) -> XMPPMessage? {
//        print("MESSAGE")
        return message
    }
   
    func xmppStreamDidFilterStanza(_ sender: XMPPStream) {
//        print(#function)
    }
    
    func xmppStream(_ sender: XMPPStream, didReceive message: XMPPMessage) {
        let liveIncomingGeneration = self.archiveEngineConnectionGeneration(for: sender)

        self.logConnectionDiagnostics(
            event: "stanza_receive_message",
            details: [
                "id": message.elementID ?? "none",
                "type": message.type ?? "chat",
                "to": message.to?.bare ?? "none",
                "from": message.from?.bare ?? "none"
            ]
        )
        self.connectionResilience.noteInboundActivity("message")
        if SettingManager.logEnabled {
            DDLogInfo("R. message: to \(message.to?.bare ?? "none"), from \(message.from?.bare ?? "none"), id \(message.elementID ?? "none")")
        }
        // MUC is unsupported. Inspect transport leaves, not forwarded message content.
        if !isArchivedMessage(message) {
            let leaf = getCarbonCopyMessageContainer(message)
                ?? getCarbonForwardedMessageContainer(message) ?? message
            if MUCMessagePolicy.shouldIgnore(message) || MUCMessagePolicy.shouldIgnore(leaf) { return }
        }
        #if DEBUG
        if !isArchivedMessage(message), sender === xmppStream, sender.isAuthenticated,
           sender.myJID?.bare == jid, receiveRecordingSignal(message, tracked: false) { return }
        #endif
        //pass delayed message from offline storage, cos it doesnt have unique stanza id
        if message.delayedDeliveryReasonDescription == "Offline Storage" {
            if sender === self.xmppStream && sender.isAuthenticated,
               !isArchivedMessage(message), !isCarbonCopy(message), !isCarbonForwarded(message) {
                _ = self.botCatalog.receive(message: message, from: sender, delayed: true)
            }
            return
        }
        if sender === self.xmppStream && sender.isAuthenticated,
           !isArchivedMessage(message), !isCarbonCopy(message), !isCarbonForwarded(message),
           self.botCatalog.receive(message: message, from: sender) {
            return
        }
        let archiveDisposition = self.mam.observeOriginalArchiveResult(message, from: sender)
        if archiveDisposition == .excludedRegularProjection || archiveDisposition == .rejectedSearchResult { return }
        let didObserveArchiveResult: Bool
        if case .tracked = archiveDisposition { didObserveArchiveResult = true }
        else { didObserveArchiveResult = false }
        let omemoCleanup = self.omemo.omemo2PreKeyCleanup
        let omemoIngress = omemoCleanup.beginIngress()
        var didRouteArchiveResultToPersistence = false
        var didIntentionallyConsumeArchiveResult = false
        defer {
            if didObserveArchiveResult {
                if didRouteArchiveResultToPersistence {
                    _ = self.mam
                        .recordDeferredArchivePersistenceRouting(message)
                } else if didIntentionallyConsumeArchiveResult {
                    _ = self.mam
                        .recordDeferredArchiveControlConsumption(message)
                }
            }
            omemoCleanup.finishIngress(id: omemoIngress)
        }
        if MUCMessagePolicy.shouldIgnore(message) ||
            getArchivedMessageContainer(message).map(MUCMessagePolicy.shouldIgnore) == true {
            didIntentionallyConsumeArchiveResult = true
            return
        }
        #if DEBUG
        if didObserveArchiveResult, sender === xmppStream, sender.isAuthenticated,
           sender.myJID?.bare == jid, receiveRecordingSignal(message, tracked: true) {
            didIntentionallyConsumeArchiveResult = true
            return
        }
        #endif
        let context: OMEMOReceiveContext = isArchivedMessage(message) ? .archive :
            ((isCarbonCopy(message) || isCarbonForwarded(message)) ? .carbon : .live)
        let authenticatedScheduleDelivery = sender === self.xmppStream && sender.isAuthenticated &&
            (context != .archive || didObserveArchiveResult)
        let prepared = self.omemo.prepareIncoming(message, context: context,
            authenticatedScheduleDelivery: authenticatedScheduleDelivery)
        if didObserveArchiveResult, case .consumed(.duplicate) = prepared,
           let storage = self.omemo.omemo2Storage,
           let localID = try? storage.localBundle().deviceID,
           self.messages.receiveAuthenticatedArchivedReplay(message, localDeviceID: localID) {
            didRouteArchiveResultToPersistence = true
            return
        }
        guard let message = prepared.message else {
            didIntentionallyConsumeArchiveResult = true
            return
        }
        let preparedLeaf = getArchivedMessageContainer(message)
            ?? getCarbonCopyMessageContainer(message)
            ?? getCarbonForwardedMessageContainer(message) ?? message
        if MUCMessagePolicy.shouldIgnore(message) || MUCMessagePolicy.shouldIgnore(preparedLeaf) {
            didIntentionallyConsumeArchiveResult = true
            return
        }
        if context == .archive, let leaf = getArchivedMessageContainer(message),
           SCEReceivePolicy.hasRewriteControl(leaf) {
            didIntentionallyConsumeArchiveResult = true
            return
        }
        if message.type != "headline", SCEReceivePolicy.hasRewriteControl(message) { return }
        let encryption = prepared.provenance
        let authenticatedSender = prepared.authenticatedSender
        if case .failed = prepared {
            if context == .live, self.msgDeleteManager.read(headline: message,
                    encryption: encryption, sourceStream: sender) == true {
                return
            }
            // Only verified content may reach semantic routers. A failed
            // encrypted stanza still has a safe history/error projection.
            if self.mam.readMessage(message, encryption: encryption, authenticatedSender: authenticatedSender) {
                didIntentionallyConsumeArchiveResult = true
            } else if isArchivedMessage(message) {
                didRouteArchiveResultToPersistence = true
                self.messages.receiveArchived(message, encryption: encryption, authenticatedSender: authenticatedSender,
                        verifiedRewriteArchive: didObserveArchiveResult ? self.mam.verifiedRewriteArchive(for: message, on: sender) : nil)
            } else if isCarbonCopy(message) {
                self.messages.receiveCarbon(message, encryption: encryption,
                    authenticatedSender: authenticatedSender,
                    authenticatedScheduleDelivery: authenticatedScheduleDelivery)
            } else if isCarbonForwarded(message) {
                self.messages.receiveCarbonForwarded(message, encryption: encryption, authenticatedSender: authenticatedSender, liveIncomingConnectionGeneration: liveIncomingGeneration)
            } else {
                self.messages.receiveRuntime(message, encryption: encryption, authenticatedSender: authenticatedSender, liveIncomingConnectionGeneration: liveIncomingGeneration)
            }
            return
        }
        // A BOTUI control is transient even when a server incorrectly returns
        // it in history. Classify only the direct leaf of an authenticated
        // transport; nested user forwards remain ordinary message content.
        if sender === self.xmppStream, sender.isAuthenticated {
            let controlLeaf: XMPPMessage?
            if isArchivedMessage(message) {
                let scopeIsValid = didObserveArchiveResult &&
                    message.from?.bare == self.jid && message.from?.resource == nil &&
                    message.to?.bare == self.jid && sender.myJID?.bare == self.jid
                controlLeaf = scopeIsValid ? getArchivedMessageContainer(message) : nil
            } else if isCarbonCopy(message) || isCarbonForwarded(message) {
                let scopeIsValid = sender.myJID?.bare == self.jid &&
                    message.from?.bare == self.jid && message.to?.bare == self.jid
                if scopeIsValid && isCarbonCopy(message) {
                    controlLeaf = getCarbonCopyMessageContainer(message)
                } else if scopeIsValid {
                    controlLeaf = getCarbonForwardedMessageContainer(message)
                } else {
                    controlLeaf = nil
                }
            } else {
                controlLeaf = message.to?.bare == self.jid ? message : nil
            }
            if let controlLeaf, BotWebAppLaunch.isScopedControl(controlLeaf, owner: self.jid) {
                if !isArchivedMessage(message), !isCarbonCopy(message), !isCarbonForwarded(message),
                   let generation = archiveEngineConnectionGeneration(for: sender),
                   let localJID = sender.myJID?.full,
                   (!encryption.isEncrypted || authenticatedSender?.owner == jid && authenticatedSender != nil) {
                    _ = BotWebAppLaunch.receiveLive(controlLeaf, coordinator: botWebAppLaunches,
                        owner: jid, localJID: localJID, stream: generation,
                        authenticatedSender: authenticatedSender?.jid)
                }
                // The user-visible launch route is attached separately. A
                // malformed or replayed service stanza is never chat history.
                didIntentionallyConsumeArchiveResult = didObserveArchiveResult
                return
            }
            if let controlLeaf, BotCallbackProtocol.isScopedControl(controlLeaf, owner: self.jid) {
                if !isArchivedMessage(message), !isCarbonCopy(message), !isCarbonForwarded(message),
                   let generation = archiveEngineConnectionGeneration(for: sender),
                   let localJID = sender.myJID?.full {
                    _ = botCallbackAnswers.receive(controlLeaf, owner: jid, localJID: localJID, generation: generation)
                }
                didIntentionallyConsumeArchiveResult = didObserveArchiveResult
                return
            }
        }
        if encryption.isAuthenticated,
           self.trustSharingManager.didReceivedListOfContactsDevices(message: message, encryption: encryption) {
            didIntentionallyConsumeArchiveResult = true
            return
        }
        let canonicalGroupRouting = self.routeCanonicalGroupMessage(message)
        if canonicalGroupRouting == .consumed {
            didIntentionallyConsumeArchiveResult = true
            return
        }
        
        switch message.messageType ?? .chat {
            case .chat, .normal:

            if self.mam.readMessage(message, encryption: encryption, authenticatedSender: authenticatedSender) {
                didIntentionallyConsumeArchiveResult = true
                return
            }
            
            if self.notifications.read(withMessage: message) {
                didIntentionallyConsumeArchiveResult = true
                return
            }
            if self.chatStates.read(withMessage: message) {
                didIntentionallyConsumeArchiveResult = true
                return
            } else if isArchivedMessage(message) {
                
                if let bareMessage = getArchivedMessageContainer(message) {
                    if let favoritesNode = AccountManager.shared.find(for: self.jid)?.favorites.node,
                       [bareMessage.to?.bare, bareMessage.from?.bare].contains(favoritesNode) {
                        AccountManager.shared.find(for: self.jid)?.action({ user, stream in
                            user.favorites.receiveSaved(message: message, encryption: encryption, authenticatedSender: authenticatedSender)
                        })
                        
                        didIntentionallyConsumeArchiveResult = true
                        return
                    }
                    if self.akeManager.didReceivedVerificationMessage(message: bareMessage) {
                        didIntentionallyConsumeArchiveResult = true
                        return
                    }
                    
                    if self.trustSharingManager.didReceivedListOfContactsDevices(message: bareMessage, encryption: encryption) {
                        didIntentionallyConsumeArchiveResult = true
                        return
                    }
                    if VoIPManager.shared.onReceiveMessage(bareMessage, owner: self.jid, archivedDate: getDeliveryTime(bareMessage, owner: self.jid) ?? getDelayedDate(message)) {
                        didIntentionallyConsumeArchiveResult = true
                        return
                    }
                    if self.xTokens.receive(sender, withMessage: bareMessage) {
                        didIntentionallyConsumeArchiveResult = true
                        return
                    }
                }
                if self.chatMarkers.read(withMessage: message) {
                    didIntentionallyConsumeArchiveResult = true
                    return
                } else {
                    didRouteArchiveResultToPersistence = true
                    self.messages.receiveArchived(message, encryption: encryption, authenticatedSender: authenticatedSender,
                        verifiedRewriteArchive: didObserveArchiveResult ? self.mam.verifiedRewriteArchive(for: message, on: sender) : nil)
                }
            } else if isPriorityMessage(message) {
                if let bareMessage = getPriorityMessageContainer(message) {
                    if self.akeManager.didReceivedVerificationMessage(message: bareMessage) {
                        return
                    }
                }
            } else if isCarbonCopy(message) {
                if let bareMessage = getCarbonCopyMessageContainer(message) {
                    if let favoritesNode = AccountManager.shared.find(for: self.jid)?.favorites.node,
                       [bareMessage.to?.bare, bareMessage.from?.bare].contains(favoritesNode) {
                        AccountManager.shared.find(for: self.jid)?.action({ user, stream in
                            user.favorites.receiveSaved(message: message, encryption: encryption, authenticatedSender: authenticatedSender)
                        })
                        
                        return
                    }
                    if self.akeManager.didReceivedVerificationMessage(message: bareMessage) {
                        return
                    }
                    if self.chatStates.read(withMessage: bareMessage) {
                        return
                    } else if VoIPManager.shared.onReceiveMessage(bareMessage, owner: self.jid, archivedDate: getDeliveryTime(bareMessage, owner: self.jid) ?? getDelayedDate(message), runtime: true, outgoing: true) {
                        return
                    }
                }
                if self.chatMarkers.read(withMessage: message) {
                    return
                } else {
                    self.messages.receiveCarbon(message, encryption: encryption,
                        authenticatedSender: authenticatedSender,
                        authenticatedScheduleDelivery: authenticatedScheduleDelivery)
                }
                
            } else if isCarbonForwarded(message) {
                if let bareMessage = getCarbonForwardedMessageContainer(message) {
                    if let favoritesNode = AccountManager.shared.find(for: self.jid)?.favorites.node,
                       [bareMessage.to?.bare, bareMessage.from?.bare].contains(favoritesNode) {
                        AccountManager.shared.find(for: self.jid)?.action({ user, stream in
                            user.favorites.receiveSaved(message: message, encryption: encryption, authenticatedSender: authenticatedSender)
                        })
                        
                        return
                    }
                    if self.akeManager.didReceivedVerificationMessage(message: bareMessage) {
                        return
                    }
                    if VoIPManager.shared.onReceiveMessage(bareMessage, owner: self.jid, archivedDate: getDeliveryTime(bareMessage, owner: self.jid) ?? getDelayedDate(message), runtime: true, outgoing: true) {
                        return
                    } else if self.deliveryReceipts.read(withMessage: bareMessage) {
                        return
                    } else if self.chatStates.read(withMessage: bareMessage) {
                        return
                    }
                }
                if self.chatMarkers.read(withMessage: message) {
                    return
                } else {
                    self.messages.receiveCarbonForwarded(message, encryption: encryption, authenticatedSender: authenticatedSender, liveIncomingConnectionGeneration: liveIncomingGeneration)
                }
            } else {
                if let favoritesNode = AccountManager.shared.find(for: self.jid)?.favorites.node,
                   [message.to?.bare, message.from?.bare].contains(favoritesNode) {
                    AccountManager.shared.find(for: self.jid)?.action({ user, stream in
                        user.favorites.receiveSaved(message: message, encryption: encryption, authenticatedSender: authenticatedSender)
                    })
                    
                    return
                }
                if self.akeManager.didReceivedVerificationMessage(message: message) {
                    return
                }
                if self.chatMarkers.read(withMessage: message) {
                    return
                }
                if VoIPManager.shared.onReceiveMessage(
                    message, owner: self.jid, archivedDate: nil, runtime: true,
                    allowLiveProposal: context == .live && sender === self.xmppStream &&
                        sender.isAuthenticated && sender.myJID?.bare == self.jid
                ) {
                    return
                }
                if self.deliveryReceipts.read(withMessage: message) {
                    return
                }
                self.devices.readMessage(message: message)
                if self.xTokens.receive(sender, withMessage: message) {
                    
                }
                if self.akeManager.didReceivedVerificationMessage(message: message) {
                    return
                } else if self.trustSharingManager.didReceivedListOfContactsDevices(message: message, encryption: encryption) {
                    return
                } else {
                    self.messages.receiveRuntime(message, encryption: encryption, authenticatedSender: authenticatedSender, liveIncomingConnectionGeneration: liveIncomingGeneration)
                }
            }
        case .groupchat:
            break
        case .headline:
            if self.deliveryManager.read(headline: message) {
                return
            }
            if self.akeManager.didReceivedVerificationMessage(message: message) {
                return
            }
            if isPriorityMessage(message) {
                if let bareMessage = getPriorityMessageContainer(message) {
                    if self.akeManager.didReceivedVerificationMessage(message: bareMessage) {
                        return
                    }
                }
            }
            if self.devices.readHeadline(message) {
                return
            }
            if self.x509Manager.readHeadline(message) {
                return
            }
            if self.omemo.onContactDeviceListReceiveHeadline(message) {
                return
            }
            if self.omemo.onContactDeviceReceiveHeadline(message) {
                return
            }
            if self.omemo.onEncryptionUpdateReceiveHeadline(message) {
                return
            }
            if self.avatarManager.readMessage(message) {
                return
            }
            if self.msgDeleteManager.read(headline: message, encryption: encryption, authenticatedSender: authenticatedSender, sourceStream: sender) {
                return
            }
            if sender === self.xmppStream, sender.isAuthenticated,
               self.messageSchedule.read(headline: message, localJID: sender.myJID?.full) {
                return
            }
            if self.trustSharingManager.didReceivedTrustedSharingEvent(message: message) {
                return
            }
        case .error:
            if self.deliveryManager.read(error: message) {
                return
            }
            if self.messages.read(error: message) {
                return
            }
        }
    }

    func xmppStream(_ sender: XMPPStream, willSend message: XMPPMessage) -> XMPPMessage? {
        let isBotCallback = !SCEReceivePolicy.children(of: message, named: "callback",
                                                        xmlns: BotCallbackProtocol.namespace).isEmpty
        let isTransientWebApp = BotWebAppTransientCommand.isReserved(message)
        guard sender === self.xmppStream else {
            if isTransientWebApp { botWebAppSendPermits.finish(message.elementID, sent: false) }
            return isBotCallback || isTransientWebApp ? nil : message
        }
        let stanzaID = message.elementID ?? ""
        let isNormalDisplayed = stanzaID.hasPrefix("ChatMarkers: ") &&
            message.element(forName: "displayed", xmlns: "urn:xmpp:chat-markers:0") != nil
        let isDeferredDisplayed = stanzaID.hasPrefix("deferred-displayed-")
        if isBotCallback {
            guard AccountManager.shared.find(for: jid) === self,
                  botCallbackSendPermits.authorize(message, generation: archiveEngineConnectionGeneration(for: sender)) else {
                cancelBotCallbackAnswer(message)
                _ = self.primaryStreamStanzaTracker.noteSendFiltered(id: message.elementID)
                return nil
            }
        }
        if isTransientWebApp {
            guard AccountManager.shared.find(for: jid) === self,
                  botWebAppSendPermits.authorize(message, generation: archiveEngineConnectionGeneration(for: sender)) else {
                botWebAppSendPermits.finish(message.elementID, sent: false)
                _ = self.primaryStreamStanzaTracker.noteSendFiltered(id: message.elementID)
                return nil
            }
        }
        if isNormalDisplayed || isDeferredDisplayed {
            guard AccountManager.shared.find(for: jid) === self,
                  let realm = try? WRealm.safe() else {
                _ = self.primaryStreamStanzaTracker.noteSendFiltered(id: message.elementID)
                return nil
            }
            realm.refresh()
            guard DeferredDisplayedMarkerStore.allowsNormalDisplayedAtWillSend(message, owner: jid, in: realm),
                  DeferredDisplayedMarkerCoordinator.shared.allowsDeferredAtWillSend(
                    message, owner: jid, generation: archiveEngineConnectionGeneration(for: sender), in: realm
                  ) else {
                _ = self.primaryStreamStanzaTracker.noteSendFiltered(id: message.elementID)
                return nil
            }
        }
        guard self.preparePrimaryStreamStanzaForSend(message, finalDelegate: true,
            allowStartupDeferral: !(isNormalDisplayed || isDeferredDisplayed || isBotCallback || isTransientWebApp)) else {
            if isBotCallback { cancelBotCallbackAnswer(message) }
            if isTransientWebApp { botWebAppSendPermits.finish(message.elementID, sent: false) }
            return nil
        }
        self.omemo.queuePreparedOMEMO2Transport(message, finalDelegate: true)
        return message
    }
    
    func xmppStream(_ sender: XMPPStream, didSend message: XMPPMessage) {
        self.notePrimaryStreamStanzaDidSend(message, fromPrimaryStream: sender === self.xmppStream)
        if sender === self.xmppStream, BotWebAppTransientCommand.isReserved(message) {
            botWebAppSendPermits.finish(message.elementID, sent: true)
        }
        self.logConnectionDiagnostics(
            event: "stanza_send_message",
            details: [
                "id": message.elementID ?? "none",
                "type": message.type ?? "chat",
                "to": message.to?.bare ?? "none",
                "from": message.from?.bare ?? "none"
            ]
        )
        if SettingManager.logEnabled {
            DDLogInfo("S. message: to \(message.to?.bare ?? "none"), from \(message.from?.bare ?? "none"), id \(message.elementID ?? "none")")
        }
    }
    
    func xmppStream(_ sender: XMPPStream, didFailToSend message: XMPPMessage, error: Error) {
        self.notePrimaryStreamStanzaDidFailToSend(message, fromPrimaryStream: sender === self.xmppStream)
        self.logConnectionDiagnostics(
            event: "stanza_send_failed_message",
            details: [
                "id": message.elementID ?? "none",
                "type": message.type ?? "chat"
            ],
            error: error
        )
//        self.messages.changeMessageState(message, to: .error)
        if BotWebAppTransientCommand.isReserved(message) {
            botWebAppSendPermits.finish(message.elementID, sent: false)
            return
        }
        if !SCEReceivePolicy.children(of: message, named: "callback", xmlns: BotCallbackProtocol.namespace).isEmpty {
            self.botCallbackSendPermits.cancel(message.elementID)
            self.cancelBotCallbackAnswer(message)
            return
        }
        if self.sendCoordinator.localSendFailed(message: message, error: error) {
            return
        }
        self.messages.fail(message: message)
    }

    func xmppStream(_ sender: XMPPStream, didFailToSend iq: XMPPIQ, error: Error) {
        if sender === self.xmppStream {
            self.messageSchedule.outgoingIQWasBlocked(iq)
            self.contactLastActivity.sendFailed(iq, on: sender)
        }
        self.notePrimaryStreamStanzaDidFailToSend(iq, fromPrimaryStream: sender === self.xmppStream)
        self.logConnectionDiagnostics(
            event: "stanza_send_failed_iq",
            details: [
                "id": iq.elementID ?? "none",
                "type": iq.type ?? "none"
            ],
            error: error
        )
    }

    func xmppStream(_ sender: XMPPStream, didFailToSend presence: XMPPPresence, error: Error) {
        guard sender === self.xmppStream else { return }
        self.notePrimaryStreamStanzaDidFailToSend(presence, fromPrimaryStream: sender === self.xmppStream)
        self.logConnectionDiagnostics(
            event: "stanza_send_failed_presence",
            details: [
                "id": presence.elementID ?? "none",
                "type": presence.type ?? "available"
            ],
            error: error
        )
        self.gracefulDisconnectPresenceCompleted(presence, stream: sender, sent: false)
        self.startupPresenceDidFail(presence)
    }

    func xmppStreamWasTold(toAbortConnect sender: XMPPStream) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream told-to-abort-connect jid=\(self.jid)")
            return
        }
        self.logConnectionDiagnostics(event: "connect_abort_told")
    }

    func xmppStreamDidSendClosingStreamStanza(_ sender: XMPPStream) {
        guard sender === self.xmppStream else {
            DDLogDebug("ignore stale primary stream closing-stream-stanza jid=\(self.jid)")
            return
        }
        self.logConnectionDiagnostics(event: "disconnect_closing_stream_sent")
    }
    
    
    func xmppStream(_ sender: XMPPStream, willSecureWithSettings settings: NSMutableDictionary) {
        self.markStartTLSDelegateCallbackEntered()
        self.logConnectionDiagnostics(
            event: "tls_delegate_callback_entered",
            details: [
                "willSetManualTrustEvaluation": false,
                "tlsPeer": sender.effectiveCertificatePeerName ?? "none"
            ]
        )
        self.logConnectionDiagnostics(
            event: "tls_will_secure",
            details: [
                "manualTrustEvaluation": false,
                "tlsPeer": sender.effectiveCertificatePeerName ?? "none"
            ]
        )
    }
    
    func xmppStream(_ sender: XMPPStream, didReceive trust: SecTrust, completionHandler: @escaping (Bool) -> Void) {
//        print(trust)
        self.logConnectionDiagnostics(event: "tls_trust_callback_entered")
        let shouldTrust = XMPPStreamTLSTrustEvaluator.evaluate(
            trust,
            peerName: sender.effectiveCertificatePeerName
        )
        self.logConnectionDiagnostics(
            event: "tls_trust_evaluated",
            details: [
                "shouldTrust": shouldTrust,
                "tlsPeer": sender.effectiveCertificatePeerName ?? "none"
            ]
        )
        self.logConnectionDiagnostics(
            event: "tls_trust_completion_called",
            details: ["shouldTrust": shouldTrust]
        )
        completionHandler(shouldTrust)
        
//        if !(SettingManager.shared.getKey(for: self.jid, scope: .trustCertificatePolicy, key: "allowed") ?? "" == "true") {
//            let domain = sender.myJID?.domain ?? ""
//            let jid = self.jid
//            DispatchQueue.main.async {
//                if let vc = UIApplication.getTopMostViewController() {
//                    TrustCertificatePresenter(domain: domain, jid: jid).present(in: vc, animated: true, completion: completionHandler)
//                }
//            }
//        } else {
//            completionHandler(true)
//        }
    }
    
    func xmppStreamRequestXToken(_ elementId: String) {
        self.logConnectionDiagnostics(
            event: "xtoken_requested",
            details: ["id": elementId]
        )
        self.xTokens.tokensSupport = true
        self.xTokens.queryIds.insert(elementId)
    }
    
    func xmppStreamResponseXToken(_ iq: XMPPIQ) {
        self.logConnectionDiagnostics(
            event: "xtoken_response",
            details: ["id": iq.elementID ?? "none"]
        )
        _ = self.xTokens.read(withIQ: iq)
    }
    
    internal func installDevicesRegistrationDelegate(on stream: XMPPStream) {
        if let previous = devicesRegistrationDelegate, let previousStream = previous.stream {
            previousStream.removeDelegate(previous, delegateQueue: queue)
        }
        guard stream === xmppStream,
              let generation = devices.authenticationAttemptGeneration(on: stream) else {
            devicesRegistrationDelegate = nil
            return
        }
        let delegate = DevicesRegistrationStreamDelegate(account: self, stream: stream,
            authenticationGeneration: generation)
        devicesRegistrationDelegate = delegate
        stream.addDelegate(delegate, delegateQueue: queue)
    }

}


extension Account: XMPPStreamManagementDelegate {

    func xmppStreamManagement(_ sender: XMPPStreamManagement, didPrepare checkpoint: XMPPStreamManagementResumeCheckpoint) {
        guard sender === sm else { return }
        savePrimarySMCheckpoint(checkpoint)
    }
    
    func xmppStreamManagement(_ sender: XMPPStreamManagement, wasEnabled enabled: DDXMLElement) {
        self.primaryStreamAckRequestCoordinator.reset()
        self.logConnectionDiagnostics(
            event: "stream_management_enabled"
        )
        self.sendReadiness.markStreamManagementEnabled()
        self.connectionResilience.noteInboundActivity("stream-management-enabled")
    }
    
    func xmppStreamManagement(_ sender: XMPPStreamManagement, wasNotEnabled failed: DDXMLElement) {
        self.primaryStreamAckRequestCoordinator.reset()
        self.logConnectionDiagnostics(
            event: "stream_management_not_enabled"
        )
        self.sendReadiness.markStreamManagementEnableFailed(reason: failed.name)
//        AccountManager.shared.markAsConnecting(jid: self.jid)
//        self.smStorage.removeAll(for: self.xmppStream)
//        self.disconnect(hard: true)
//        self.resetStream()
//        self.asyncConnect()
        if failed.element(forName: "item-not-found") != nil {
            DispatchQueue.main.async {
                ToastPresenter().presentError(message: L10n.text("connection__stream_management__session_not_found", fallback: "SM session not found"))
            }
        } else {
            DispatchQueue.main.async {
                ToastPresenter().presentError(message: L10n.format("connection__stream_management__session_error", fallback: "SM session error. %@", arguments: [String(describing: failed.children?.compactMap({ return $0.name }).reduce(" ", +) ?? "")]))
            }
        }
        DDLogDebug("strict send readiness keeps account gated after stream management enable failure jid=\(self.jid)")
    }

    func xmppStreamManagementDidRequestAck(_ sender: XMPPStreamManagement) {
        self.primaryStreamAckRequestCoordinator.noteAckRequestSent()
        self.logConnectionDiagnostics(event: "stream_management_ack_requested")
    }

    private func persistAcknowledgedDisplayedMarkers(_ evidence: [PrimaryStreamAcknowledgedTransmission]) {
        guard !evidence.isEmpty, AccountManager.shared.find(for: jid) === self else { return }
        do {
            let realm = try WRealm.safe()
            guard !realm.isInWriteTransaction else { return }
            var acknowledged = [DeferredDisplayedAcknowledgedMarker]()
            try realm.write {
                guard AccountManager.shared.find(for: jid) === self else { return }
                acknowledged = DeferredDisplayedMarkerStore.acknowledgeTrackedMarkersAndCollect(evidence, owner: jid, in: realm)
            }
            if !acknowledged.isEmpty, AccountManager.shared.find(for: jid) === self,
               archiveEngineConnectionGeneration(for: xmppStream) != nil {
                DeferredDisplayedMarkerCoordinator.shared.kickPending(owner: jid)
                for marker in acknowledged {
                    SyncUnknownReadResolutionCoordinator.shared.schedule(marker, account: self)
                }
            }
        } catch {
            DDLogDebug("Unable to persist acknowledged displayed marker: \(error.localizedDescription)")
        }
    }

    func xmppStreamManagement(_ sender: XMPPStreamManagement, didReceiveAckForStanzaIds stanzaIds: [Any]) {
        guard sender === self.sm else { return }
        let ackedIds = stanzaIds.compactMap { $0 as? String }
        self.omemo.acknowledgePreparedOMEMO2Transports(ackedIds)
        let evidence = self.primaryStreamStanzaTracker.noteAckWithTransmissionEvidence(ids: ackedIds)
        self.persistAcknowledgedDisplayedMarkers(evidence)
        self.primaryStreamAckRequestCoordinator.noteAcknowledgedStanzaIds(ackedIds)
        self.logConnectionDiagnostics(
            event: "stream_management_ack_received",
            details: ["ackedCount": stanzaIds.count]
        )
        self.connectionResilience.noteStreamManagementAck()
    }

    func xmppStreamManagement(_ sender: XMPPStreamManagement, stanzaIdForSentElement element: XMPPElement) -> Any? {
        PrimaryStreamStanzaIdentifier.ensureID(on: element)
    }
}

#if DEBUG
extension Account {
    private func receiveRecordingSignal(_ message: XMPPMessage, tracked: Bool) -> Bool {
        let config = AccountGalleryConfiguration(owner: jid)
        guard let signal = RecordingSignal.parse(message, owner: jid, node: notifications.node,
                                                 gallery: config.currentGalleryURL, tracked: tracked) else { return false }
        CallRecordingIndex.shared.receive(signal, owner: jid, gallery: config.currentGalleryIdentity)
        return true
    }
}
#endif
