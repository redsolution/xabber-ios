import XCTest
@testable import xabber

final class AccountTokenHTTPBootstrapTests: XCTestCase {
    private final class AccountManagerSpy: XabberAccountManager {
        var cachedToken: String?
        var requestStarts = true
        private(set) var requestedAccounts: [String] = []

        override func token(for account: String, now: TimeInterval) -> String? {
            cachedToken
        }

        override func requestToken(
            for account: String,
            callback: ((String?) -> Void)? = nil
        ) -> Bool {
            requestedAccounts.append(account)
            return requestStarts
        }
    }

    func testMissingUsableTokenStartsHTTPAuthenticationForSelectedAccount() {
        let manager = AccountManagerSpy()
        let account = "alice@example.test"

        let started = manager.requestTokenIfNeeded(for: account)

        XCTAssertTrue(started)
        XCTAssertEqual(manager.requestedAccounts, [account])
    }

    func testValidCachedTokenDoesNotStartAnotherAuthentication() {
        let manager = AccountManagerSpy()
        manager.cachedToken = "valid-account-token"

        let started = manager.requestTokenIfNeeded(for: "alice@example.test")

        XCTAssertFalse(started)
        XCTAssertTrue(manager.requestedAccounts.isEmpty)
    }

    func testSettingsWithoutAnAccountDoesNotStartAuthentication() {
        let manager = AccountManagerSpy()

        let started = manager.requestTokenIfNeeded(for: "")

        XCTAssertFalse(started)
        XCTAssertTrue(manager.requestedAccounts.isEmpty)
    }

    func testExplicitUnlinkDoesNotRestartAutomaticAuthentication() {
        let manager = AccountManagerSpy()
        let account = "explicit-unlink-\(UUID().uuidString)@example.test"
        defer { CredentialsManager.shared.removeXabberAccountLink(for: account) }
        manager.unlink(for: account)
        XCTAssertFalse(manager.requestTokenIfNeeded(for: account))
        XCTAssertTrue(manager.requestedAccounts.isEmpty)
    }

    func testExpiredLegacyTokenPreservesItsAccountLink() {
        let manager = XabberAccountManager()
        let account = "legacy-link-\(UUID().uuidString)@example.test"
        let credentials = CredentialsManager.shared
        defer {
            credentials.removeXabberAccountToken(for: account)
            credentials.removeXabberAccountTokenExpire(for: account)
            credentials.removeXabberAccountLink(for: account)
        }
        credentials.setXabberAccountToken(for: account, token: "expired-token")
        credentials.setXabberAccountTokenExpire(for: account, expire: 999)

        XCTAssertNil(manager.token(for: account, now: 1_000))
        XCTAssertTrue(manager.hasLinkedAccount(for: account))
        XCTAssertNil(CredentialsManager.getXabberAccountToken(for: account))
    }

    func testRejectedTokenKeepsLinkUntilExplicitUnlink() {
        let manager = XabberAccountManager()
        let account = "retained-link-\(UUID().uuidString)@example.test"
        let credentials = CredentialsManager.shared
        defer {
            credentials.removeXabberAccountToken(for: account)
            credentials.removeXabberAccountTokenExpire(for: account)
            credentials.removeXabberAccountLink(for: account)
        }
        credentials.setXabberAccountToken(for: account, token: "rejected-token")

        manager.clearToken(for: account)
        XCTAssertTrue(manager.hasLinkedAccount(for: account))

        manager.unlink(for: account)
        XCTAssertFalse(manager.hasLinkedAccount(for: account, previouslyVerified: true))
    }

    func testUnavailableAccountReportsThatAuthenticationDidNotStart() {
        let manager = AccountManagerSpy()
        manager.requestStarts = false

        let started = manager.requestTokenIfNeeded(for: "offline@example.test")

        XCTAssertFalse(started)
        XCTAssertEqual(manager.requestedAccounts, ["offline@example.test"])
    }
}

final class AccountAuthorizationRecoveryTests: XCTestCase {
    private final class Fixture {
        var token: String?
        var linked = true
        var active = true
        var requests = [String]()
        var replies = [(AccountAuthorizationRecovery.Credential?) -> Void]()
        var scheduled = [(TimeInterval, () -> Void)]()
        var cancelled = Set<Int>()
        var stored = [String]()
        lazy var recovery = AccountAuthorizationRecovery(
            token: { [unowned self] _ in self.token },
            linked: { [unowned self] _ in self.linked },
            canAttempt: { [unowned self] in self.active },
            request: { [unowned self] jid, reply in
                self.requests.append(jid)
                self.replies.append(reply)
                return true
            },
            store: { [unowned self] _, credential in
                self.token = credential.token
                self.stored.append(credential.token)
            },
            schedule: { [unowned self] delay, action in
                let id = self.scheduled.count
                self.scheduled.append((delay, action))
                return { [weak self] in self?.cancelled.insert(id) }
            }
        )
        func runRetry(_ index: Int) { if !cancelled.contains(index) { scheduled[index].1() } }
    }

    func testExpiredLinkedAccountRetriesNetworkFailureThenRecoversWithoutUnlinking() {
        let f = Fixture()
        var results = [String?]()
        XCTAssertTrue(f.recovery.authorize(for: "alice@example.test") { results.append($0) })
        f.replies[0](nil)
        XCTAssertTrue(f.linked)
        XCTAssertEqual(results.count, 1)
        XCTAssertNil(results[0])
        XCTAssertEqual(f.scheduled[0].0, 2)
        f.runRetry(0)
        XCTAssertEqual(f.requests.count, 2)
        f.replies[1](.init(token: "renewed", expires: 2_000))
        XCTAssertEqual(f.token, "renewed")
        XCTAssertEqual(f.stored, ["renewed"])
    }

    func testConcurrentAccountRequestsAreCoalescedAndDifferentAccountsRemainSeparate() {
        let f = Fixture()
        var results = [String?]()
        f.recovery.authorize(for: "alice@example.test") { results.append($0) }
        f.recovery.authorize(for: "ALICE@example.test") { results.append($0) }
        XCTAssertEqual(f.requests.count, 1)
        f.recovery.authorize(for: "bob@example.test") { results.append($0) }
        XCTAssertEqual(f.requests.count, 2)
        f.replies[0](.init(token: "alice-token", expires: 2_000))
        XCTAssertEqual(results.compactMap { $0 }, ["alice-token", "alice-token"])
    }

    func testUsableTokenDoesNotTriggerAnotherAuthorizationRequest() {
        let f = Fixture()
        f.token = "usable"
        var result: String?
        f.recovery.authorize(for: "alice@example.test") { result = $0 }
        XCTAssertEqual(result, "usable")
        XCTAssertTrue(f.requests.isEmpty)
    }

    func testForegroundOrNetworkRecoveryCancelsDelayedRetryAndStartsImmediately() {
        let f = Fixture()
        f.recovery.authorize(for: "alice@example.test")
        f.replies[0](nil)
        f.recovery.authorize(for: "alice@example.test")
        XCTAssertEqual(f.requests.count, 2)
        XCTAssertTrue(f.cancelled.contains(0))
        f.runRetry(0)
        XCTAssertEqual(f.requests.count, 2)
    }

    func testBackgroundDoesNotSendOrLoopRequestsAndForegroundCanRecover() {
        let f = Fixture()
        f.active = false

        XCTAssertFalse(f.recovery.authorize(for: "alice@example.test", automatically: true))
        XCTAssertTrue(f.requests.isEmpty)
        XCTAssertTrue(f.scheduled.isEmpty)
        f.active = true
        XCTAssertTrue(f.recovery.authorize(for: "alice@example.test", automatically: true))
        XCTAssertEqual(f.requests.count, 1)
    }

    func testExplicitUnlinkCancelsRetryAndLateReplyCannotRestoreCredentials() {
        let f = Fixture()
        var callbacks = 0
        f.recovery.authorize(for: "alice@example.test") { _ in callbacks += 1 }
        f.linked = false
        f.recovery.cancel(for: "alice@example.test")
        f.replies[0](.init(token: "late-token", expires: 2_000))
        XCTAssertTrue(f.stored.isEmpty)
        XCTAssertEqual(callbacks, 1)
        let g = Fixture()
        g.recovery.authorize(for: "alice@example.test")
        g.replies[0](nil)
        g.linked = false
        g.recovery.cancel(for: "alice@example.test")
        g.runRetry(0)
        XCTAssertEqual(g.requests.count, 1)
    }

    func testAutomaticRecoverySkipsUnlinkedAccountButExplicitAuthorizationCanLinkIt() {
        let f = Fixture()
        f.linked = false

        XCTAssertFalse(f.recovery.authorize(for: "alice@example.test", automatically: true))
        XCTAssertTrue(f.requests.isEmpty)
        XCTAssertTrue(f.recovery.authorize(for: "alice@example.test"))
        XCTAssertEqual(f.requests, ["alice@example.test"])
    }

    func testExplicitTokenRequestKeepsWorkingWhileAutomaticRecoveryIsPaused() {
        let f = Fixture()
        f.active = false

        XCTAssertTrue(f.recovery.authorize(for: "alice@example.test"))
        XCTAssertEqual(f.requests, ["alice@example.test"])
    }
}
