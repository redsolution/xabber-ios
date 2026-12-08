import Foundation
import XCTest
@testable import xabber

final class RedmineIssue51018Tests: XCTestCase {
    private final class Transport {
        struct Request {
            let parameters: [String: String]
            let complete: (Bool) -> Void
        }
        struct Deletion {
            let parameters: [String: String]
            let complete: (Bool) -> Void
        }
        private var storedDeletions: [Deletion] = []
        var deletions: [Deletion] {
            lock.lock()
            defer { lock.unlock() }
            return storedDeletions
        }
        func delete(_ parameters: [String: String], completion: @escaping (Bool) -> Void) {
            lock.lock()
            storedDeletions.append(Deletion(parameters: parameters, complete: completion))
            lock.unlock()
        }
        private let lock = NSLock()
        private var stored: [Request] = []
        var requests: [Request] {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        func send(_ parameters: [String: String], completion: @escaping (Bool) -> Void) {
            lock.lock()
            stored.append(Request(parameters: parameters, complete: completion))
            lock.unlock()
        }
    }

    private let manager = APNSManager.shared
    private let transport = Transport()
    private var account: Account!
    private var previousUsers: [Account] = []
    private var previousActive: Set<String> = []
    private var previousDevice: String?
    private var previousVoIP: String?

    override func setUp() {
        super.setUp()
        previousUsers = AccountManager.shared.users
        previousActive = AccountManager.shared.activeUsers.value
        previousDevice = manager.deviceToken
        previousVoIP = manager.voipToken
        manager.deviceToken = nil
        manager.voipToken = nil
        manager.registrationRequestOverride = transport.send
        manager.registrationDeleteOverride = transport.delete
        account = Account(jid: "redmine-51018@example.invalid", queue: DispatchQueue(label: "Redmine51018"))
        account.pushRegistrationLoad = { nil }
        account.pushRegistrationStore = { _ in true }
        AccountManager.shared.users = [account]
        AccountManager.shared.activeUsers.accept([account.jid])
    }

    override func tearDown() {
        // Stop any delayed callbacks before removing the fake transport.
        AccountManager.shared.users = previousUsers
        manager.registrationRequestOverride = nil
        manager.registrationDeleteOverride = nil
        manager.deviceToken = previousDevice
        manager.voipToken = previousVoIP
        AccountManager.shared.activeUsers.accept(previousActive)
        account = nil
        super.tearDown()
    }

    func testRegistrationStartsWhenDeviceTokenArrivesAfterVoIPToken() throws {
        manager.receive(voipToken: "voip-1")
        XCTAssertTrue(waitUntil { !self.account.isVoIPPushRequestSended })
        XCTAssertTrue(transport.requests.isEmpty)

        manager.receive(deviceToken: "apns-1")

        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        let parameters = try XCTUnwrap(transport.requests.first?.parameters)
        XCTAssertEqual(parameters["endpoint_key"], "apns-1")
        XCTAssertEqual(parameters["call_endpoint_key"], "voip-1")
        transport.requests.first?.complete(true)
    }

    func testRegistrationStartsWhenVoIPTokenArrivesAfterDeviceToken() throws {
        manager.receive(deviceToken: "apns-1")
        XCTAssertTrue(waitUntil { !self.account.isRegularPushRequestSended })
        XCTAssertTrue(transport.requests.isEmpty)

        manager.receive(voipToken: "voip-1")

        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        let parameters = try XCTUnwrap(transport.requests.first?.parameters)
        XCTAssertEqual(parameters["endpoint_key"], "apns-1")
        XCTAssertEqual(parameters["call_endpoint_key"], "voip-1")
        transport.requests.first?.complete(true)
    }

    func testFailedRegistrationCanBeRetriedOnNextRequest() throws {
        manager.receive(voipToken: "voip-1")
        XCTAssertTrue(waitUntil { !self.account.isVoIPPushRequestSended })
        manager.receive(deviceToken: "apns-1")
        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        try XCTUnwrap(transport.requests.first).complete(false)

        account.registerRegularPushForAccount()

        XCTAssertTrue(waitUntil { self.transport.requests.count == 2 })
        XCTAssertEqual(transport.requests.last?.parameters["endpoint_key"], "apns-1")
        transport.requests.last?.complete(true)
    }

    func testChangedDeviceTokenIsRegisteredAfterPreviousSuccess() throws {
        manager.receive(voipToken: "voip-1")
        XCTAssertTrue(waitUntil { !self.account.isVoIPPushRequestSended })
        manager.receive(deviceToken: "apns-old")
        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        try XCTUnwrap(transport.requests.first).complete(true)

        manager.receive(deviceToken: "apns-new")

        XCTAssertTrue(waitUntil { self.transport.deletions.count == 1 })
        XCTAssertEqual(transport.deletions.first?.parameters["endpoint_key"], "apns-old")
        XCTAssertEqual(transport.deletions.first?.parameters["jid"], account.jid)
        XCTAssertEqual(transport.deletions.first?.parameters["provider"], "apns")
        XCTAssertEqual(transport.requests.count, 1, "Registration must wait for deletion")
        transport.deletions.first?.complete(true)
        XCTAssertTrue(waitUntil { self.transport.requests.count == 2 }, "A changed device token must be registered even after an earlier success")
        XCTAssertEqual(transport.requests.last?.parameters["endpoint_key"], "apns-new")
        if transport.requests.count > 1 { transport.requests.last?.complete(true) }
    }

    func testChangedDeviceTokenIsRegisteredAfterPendingRequestCompletes() throws {
        manager.receive(voipToken: "voip-1")
        XCTAssertTrue(waitUntil { !self.account.isVoIPPushRequestSended })
        manager.receive(deviceToken: "apns-old")
        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })

        manager.receive(deviceToken: "apns-new")
        try XCTUnwrap(transport.requests.first).complete(true)

        XCTAssertTrue(waitUntil { self.transport.deletions.count == 1 })
        XCTAssertEqual(transport.deletions.first?.parameters["endpoint_key"], "apns-old")
        transport.deletions.first?.complete(true)
        XCTAssertTrue(waitUntil { self.transport.requests.count == 2 }, "A pending old registration must not discard a newer token")
        XCTAssertEqual(transport.requests.last?.parameters["endpoint_key"], "apns-new")
        if transport.requests.count > 1 { transport.requests.last?.complete(true) }
    }

    func testUnchangedTokensDoNotDeleteOrRegisterAgain() throws {
        manager.receive(voipToken: "voip-1")
        manager.receive(deviceToken: "apns-1")
        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        try XCTUnwrap(transport.requests.first).complete(true)
        manager.receive(deviceToken: "apns-1")
        manager.receive(voipToken: "voip-1")
        XCTAssertFalse(waitUntil(timeout: 0.3) { !self.transport.deletions.isEmpty || self.transport.requests.count > 1 })
    }

    func testChangedVoIPTokenReplacesThePreviousPair() throws {
        manager.receive(voipToken: "voip-1")
        manager.receive(deviceToken: "apns-1")
        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        try XCTUnwrap(transport.requests.first).complete(true)
        manager.receive(voipToken: "voip-2")
        XCTAssertTrue(waitUntil { self.transport.deletions.count == 1 })
        XCTAssertEqual(transport.deletions.first?.parameters["endpoint_key"], "apns-1")
        transport.deletions.first?.complete(true)
        XCTAssertTrue(waitUntil { self.transport.requests.count == 2 })
        XCTAssertEqual(transport.requests.last?.parameters["call_endpoint_key"], "voip-2")
        transport.requests.last?.complete(true)
    }

    func testFailedDeletionDoesNotRegisterNewTokenAndCanBeRetried() throws {
        manager.receive(voipToken: "voip-1")
        manager.receive(deviceToken: "apns-old")
        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        try XCTUnwrap(transport.requests.first).complete(true)
        manager.receive(deviceToken: "apns-new")
        XCTAssertTrue(waitUntil { self.transport.deletions.count == 1 })
        try XCTUnwrap(transport.deletions.first).complete(false)
        XCTAssertEqual(transport.requests.count, 1)
        account.registerRegularPushForAccount()
        XCTAssertTrue(waitUntil { self.transport.deletions.count == 2 })
        XCTAssertEqual(transport.deletions.last?.parameters["endpoint_key"], "apns-old")
        transport.deletions.last?.complete(true)
        XCTAssertTrue(waitUntil { self.transport.requests.count == 2 })
        XCTAssertEqual(transport.requests.last?.parameters["endpoint_key"], "apns-new")
        transport.requests.last?.complete(true)
    }

    func testChangedDeviceTokenDeletesPossiblyAcceptedRequestAfterFailure() throws {
        manager.receive(voipToken: "voip-1")
        manager.receive(deviceToken: "apns-old")
        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        manager.receive(deviceToken: "apns-new")
        try XCTUnwrap(transport.requests.first).complete(false)
        XCTAssertTrue(waitUntil { self.transport.deletions.count == 1 }, "A failed response may still mean the server accepted the old token")
        XCTAssertEqual(transport.deletions.first?.parameters["endpoint_key"], "apns-old")
        transport.deletions.first?.complete(true)
        XCTAssertTrue(waitUntil { self.transport.requests.count == 2 })
        XCTAssertEqual(transport.requests.last?.parameters["endpoint_key"], "apns-new")
        if transport.requests.count > 1 { transport.requests.last?.complete(true) }
    }

    func testPreviouslyStoredPairIsDeletedAfterRestartWhenTokenChanged() throws {
        account.pushRegistrationLoad = { PushRegistrationTokens(device: "apns-before-restart", voip: "voip-1") }
        manager.receive(voipToken: "voip-1")
        manager.receive(deviceToken: "apns-after-restart")
        XCTAssertTrue(waitUntil { self.transport.deletions.count == 1 })
        XCTAssertEqual(transport.deletions.first?.parameters["endpoint_key"], "apns-before-restart")
        XCTAssertTrue(transport.requests.isEmpty)
        transport.deletions.first?.complete(true)
        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        XCTAssertEqual(transport.requests.first?.parameters["endpoint_key"], "apns-after-restart")
        transport.requests.first?.complete(true)
    }

    func testLatestTokenWinsWhenItChangesAgainDuringDeletion() throws {
        manager.receive(voipToken: "voip-1")
        manager.receive(deviceToken: "apns-old")
        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        try XCTUnwrap(transport.requests.first).complete(true)
        manager.receive(deviceToken: "apns-middle")
        XCTAssertTrue(waitUntil { self.transport.deletions.count == 1 })
        manager.receive(deviceToken: "apns-new")
        transport.deletions.first?.complete(true)
        XCTAssertTrue(waitUntil { self.transport.requests.count == 2 })
        XCTAssertEqual(transport.requests.last?.parameters["endpoint_key"], "apns-new")
        XCTAssertEqual(transport.deletions.count, 1)
        transport.requests.last?.complete(true)
    }

    func testFailedStoragePreventsUntrackedRegistration() {
        let attempted = expectation(description: "Persist registration identity")
        attempted.assertForOverFulfill = false
        account.pushRegistrationStore = { _ in attempted.fulfill(); return false }
        manager.receive(voipToken: "voip-1")
        manager.receive(deviceToken: "apns-1")
        wait(for: [attempted], timeout: 2)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testFailedDeletionIsRetriedWithoutAnotherTokenEvent() throws {
        manager.receive(voipToken: "voip-1")
        manager.receive(deviceToken: "apns-old")
        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        try XCTUnwrap(transport.requests.first).complete(true)
        manager.receive(deviceToken: "apns-new")
        XCTAssertTrue(waitUntil { self.transport.deletions.count == 1 })
        try XCTUnwrap(transport.deletions.first).complete(false)
        XCTAssertTrue(waitUntil(timeout: 3) { self.transport.deletions.count == 2 })
        XCTAssertEqual(transport.deletions.last?.parameters["endpoint_key"], "apns-old")
        transport.deletions.last?.complete(true)
        XCTAssertTrue(waitUntil { self.transport.requests.count == 2 })
        XCTAssertEqual(transport.requests.last?.parameters["endpoint_key"], "apns-new")
        if transport.requests.count > 1 { transport.requests.last?.complete(true) }
    }

    func testRemovedAccountDoesNotContinuePendingReplacement() throws {
        manager.receive(voipToken: "voip-1")
        manager.receive(deviceToken: "apns-old")
        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        manager.receive(deviceToken: "apns-new")
        AccountManager.shared.users = []
        try XCTUnwrap(transport.requests.first).complete(true)
        XCTAssertFalse(waitUntil(timeout: 0.3) { !self.transport.deletions.isEmpty || self.transport.requests.count > 1 })
    }

    func testFailedRegistrationIsRetriedWithoutAnotherTokenEvent() throws {
        manager.receive(voipToken: "voip-1")
        manager.receive(deviceToken: "apns-1")
        XCTAssertTrue(waitUntil { self.transport.requests.count == 1 })
        try XCTUnwrap(transport.requests.first).complete(false)
        XCTAssertTrue(waitUntil(timeout: 3) { self.transport.requests.count == 2 })
        XCTAssertEqual(transport.requests.last?.parameters["endpoint_key"], "apns-1")
        XCTAssertTrue(transport.deletions.isEmpty)
        if transport.requests.count > 1 { transport.requests.last?.complete(true) }
    }

    func testRegistrationIdentityPersistsInKeychainPerAccount() {
        let jid = "redmine-51018-\(UUID().uuidString)@example.invalid"
        let first = Account(jid: jid, queue: DispatchQueue(label: "Redmine51018.keychain.first"))
        let second = Account(jid: jid, queue: DispatchQueue(label: "Redmine51018.keychain.second"))
        let expected = PushRegistrationTokens(device: "fixture-apns", voip: "fixture-voip")
        defer { _ = first.pushRegistrationStore(nil) }
        XCTAssertTrue(first.pushRegistrationStore(expected))
        XCTAssertEqual(second.pushRegistrationLoad(), expected)
        XCTAssertTrue(first.pushRegistrationStore(nil))
        XCTAssertNil(second.pushRegistrationLoad())
    }

    private func waitUntil(timeout: TimeInterval = 2, _ predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return predicate()
    }
}
