import XCTest
@testable import xabber

final class AccountProductsAuthorizationRaceTests: XCTestCase {

    func testEarlyConfirmationIsMatchedWhenHTTPRegistrationArrivesLater() {
        let store = XabberAccountManager.TokenCorrelationStore()
        let confirmation = XabberAccountManager.TokenConfirmation(
            requestId: "early-request",
            code: "one-time-code",
            account: "alice@example.test"
        )

        guard case .buffered = store.receive(confirmation) else {
            return XCTFail("Expected the early confirmation to be buffered")
        }

        let task = XabberAccountManager.AuthTaskItem(
            requestId: confirmation.requestId,
            account: confirmation.account
        )
        guard case .matched(let matchedConfirmation) = store.register(task) else {
            return XCTFail("Expected late HTTP registration to match the buffered confirmation")
        }

        XCTAssertEqual(matchedConfirmation, confirmation)
        XCTAssertNil(store.timeoutTask(requestId: confirmation.requestId))
    }

    func testNormalRegistrationThenConfirmationStillMatchesExactlyOnce() {
        let store = XabberAccountManager.TokenCorrelationStore()
        let task = XabberAccountManager.AuthTaskItem(
            requestId: "normal-request",
            account: "alice@example.test"
        )
        let confirmation = XabberAccountManager.TokenConfirmation(
            requestId: task.requestId,
            code: "one-time-code",
            account: task.account
        )

        guard case .waiting = store.register(task) else {
            return XCTFail("Expected task registration to wait for XMPP confirmation")
        }
        guard case .matched(let matchedTask) = store.receive(confirmation) else {
            return XCTFail("Expected XMPP confirmation to match the registered task")
        }

        XCTAssertTrue(matchedTask === task)
        guard case .duplicate = store.receive(confirmation) else {
            return XCTFail("Duplicate confirmation must not start a second token exchange")
        }
    }

    func testLateConfirmationAfterTimeoutIsIgnored() {
        let store = XabberAccountManager.TokenCorrelationStore()
        let task = XabberAccountManager.AuthTaskItem(
            requestId: "timed-out-request",
            account: "alice@example.test"
        )
        let confirmation = XabberAccountManager.TokenConfirmation(
            requestId: task.requestId,
            code: "late-code",
            account: task.account
        )

        guard case .waiting = store.register(task) else {
            return XCTFail("Expected task registration to wait")
        }

        XCTAssertTrue(store.timeoutTask(requestId: task.requestId) === task)
        guard case .duplicate = store.receive(confirmation) else {
            return XCTFail("A timed-out request must stay terminal")
        }
    }

    func testConfirmationForDifferentAccountCannotCompleteTask() {
        let store = XabberAccountManager.TokenCorrelationStore()
        let task = XabberAccountManager.AuthTaskItem(
            requestId: "account-bound-request",
            account: "alice@example.test"
        )
        let confirmation = XabberAccountManager.TokenConfirmation(
            requestId: task.requestId,
            code: "wrong-account-code",
            account: "bob@example.test"
        )

        guard case .waiting = store.register(task) else {
            return XCTFail("Expected task registration to wait")
        }
        guard case .accountMismatch(let mismatchedTask) = store.receive(confirmation) else {
            return XCTFail("Confirmation must be bound to the requesting account")
        }

        XCTAssertTrue(mismatchedTask === task)
        XCTAssertNil(store.timeoutTask(requestId: task.requestId))
    }

    func testAccountConfirmationURLDoesNotClaimGalleryConfirmation() {
        let accountAPIBaseURL = "https://api.example.test/"

        XCTAssertTrue(
            XabberAccountManager.isAccountTokenConfirmationURL(
                "https://api.example.test/xmpp_auth/code_request/confirm",
                accountAPIBaseURL: accountAPIBaseURL
            )
        )
        XCTAssertFalse(
            XabberAccountManager.isAccountTokenConfirmationURL(
                "https://gallery.example.test/api/xmpp_auth/code_request/confirm",
                accountAPIBaseURL: accountAPIBaseURL
            )
        )
    }

    func testAccountProductsRetryUsesFreshAccountAPIBearerHeaderAfter401() {
        var authorizationHeaders: [String] = []
        var requestCount = 0
        let executor = AccountProductsAuthenticatedRequestExecutor(
            tokenProvider: { "stale-account-api-token" },
            clearStoredToken: {},
            requestFreshToken: { completion in
                completion("fresh-account-api-token")
                return true
            },
            request: { token, completion in
                let headers = SubscribtionsManager.accountProductsHTTPHeaders(
                    accountAPIToken: token
                )
                authorizationHeaders.append(headers["Authorization"] ?? "")
                requestCount += 1
                completion(
                    .success(
                        statusCode: requestCount == 1 ? 401 : 200,
                        value: [:]
                    )
                )
            }
        )

        executor.execute { _ in }

        XCTAssertEqual(
            authorizationHeaders,
            [
                "Bearer stale-account-api-token",
                "Bearer fresh-account-api-token"
            ]
        )
    }

}

final class XabberAccountProvisioningTests: XCTestCase {
    func testExistingAccountDoesNotCreate() {
        var methods: [String] = []
        let provisioner = XabberAccountProvisioner { method, completion in
            methods.append(method)
            completion(200, nil)
        }
        var succeeded = false
        provisioner.prepare { succeeded = $0 }
        XCTAssertTrue(succeeded)
        XCTAssertEqual(methods, ["GET"])
    }

    func testMissingAccountCreatesOnce() {
        var methods: [String] = []
        let provisioner = XabberAccountProvisioner { method, completion in
            methods.append(method)
            if methods.count == 1 { completion(404, "Account does not exist") }
            else if method == "POST" { completion(201, nil) }
            else { completion(200, nil) }
        }
        var succeeded = false
        provisioner.prepare { succeeded = $0 }
        XCTAssertTrue(succeeded)
        XCTAssertEqual(methods, ["GET", "POST", "GET"])
    }

    func testUnrelated404DoesNotCreate() {
        var methods: [String] = []
        let provisioner = XabberAccountProvisioner { method, completion in
            methods.append(method)
            completion(404, "Not found.")
        }
        var succeeded = true
        provisioner.prepare { succeeded = $0 }
        XCTAssertFalse(succeeded)
        XCTAssertEqual(methods, ["GET"])
    }

    func testFailedCreationIsNotRetried() {
        var methods: [String] = []
        let provisioner = XabberAccountProvisioner { method, completion in
            methods.append(method)
            if method == "GET" { completion(404, "Account does not exist") }
            else { completion(500, nil) }
        }
        var succeeded = true
        provisioner.prepare { succeeded = $0 }
        XCTAssertFalse(succeeded)
        XCTAssertEqual(methods, ["GET", "POST"])
    }
    func testUnauthorizedNeverCreatesAccount() {
        var methods: [String] = []
        let provisioner = XabberAccountProvisioner { method, completion in
            methods.append(method)
            completion(401, nil)
        }
        var succeeded = true
        provisioner.prepare { succeeded = $0 }
        XCTAssertFalse(succeeded)
        XCTAssertEqual(methods, ["GET"])
    }

    func testConcurrentCreationIsVerifiedWithoutRepeatingPost() {
        var methods: [String] = []
        let provisioner = XabberAccountProvisioner { method, completion in
            methods.append(method)
            if methods.count == 1 { completion(404, "Account does not exist") }
            else if method == "POST" { completion(400, nil) }
            else { completion(200, nil) }
        }
        var succeeded = false
        provisioner.prepare { succeeded = $0 }
        XCTAssertTrue(succeeded)
        XCTAssertEqual(methods, ["GET", "POST", "GET"])
    }

    func testUnboundSubscriptionKeepsFirstAccountAfterReordering() {
        let suite = "XabberUnboundSubscriptionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SubscribtionsManager.unboundSubscriptionOwner(originalID: "42", orderedAccounts: ["first@example.test", "second@example.test"], defaults: defaults), "first@example.test")
        XCTAssertEqual(SubscribtionsManager.unboundSubscriptionOwner(originalID: "42", orderedAccounts: ["second@example.test", "first@example.test"], defaults: defaults), "first@example.test")
    }

    func testUnboundSubscriptionWaitsWhenNoAccountExists() {
        let suite = "XabberUnboundSubscriptionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(SubscribtionsManager.unboundSubscriptionOwner(originalID: "42", orderedAccounts: [], defaults: defaults))
        XCTAssertEqual(SubscribtionsManager.unboundSubscriptionOwner(originalID: "42", orderedAccounts: ["first@example.test"], defaults: defaults), "first@example.test")
    }

    func testRemovingOwnerClearsOnlyItsUnboundAssignments() {
        let suite = "XabberUnboundSubscriptionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        _ = SubscribtionsManager.unboundSubscriptionOwner(originalID: "1", orderedAccounts: ["first@example.test"], defaults: defaults)
        _ = SubscribtionsManager.unboundSubscriptionOwner(originalID: "2", orderedAccounts: ["second@example.test"], defaults: defaults)
        SubscribtionsManager.removeUnboundSubscriptionOwners(for: "first@example.test", defaults: defaults)
        XCTAssertEqual(SubscribtionsManager.unboundSubscriptionOwner(originalID: "1", orderedAccounts: ["second@example.test"], defaults: defaults), "second@example.test")
        XCTAssertEqual(SubscribtionsManager.unboundSubscriptionOwner(originalID: "2", orderedAccounts: ["first@example.test"], defaults: defaults), "second@example.test")
    }

    func testCurrentAccountMustMatchSelectedOwner() {
        XCTAssertTrue(XabberAccountManager.accountResponseMatchesOwner(["jid": "ALICE@example.test"], owner: "alice@example.test"))
        XCTAssertFalse(XabberAccountManager.accountResponseMatchesOwner(["jid": "bob@example.test"], owner: "alice@example.test"))
        XCTAssertFalse(XabberAccountManager.accountResponseMatchesOwner(nil, owner: "alice@example.test"))
    }

}
