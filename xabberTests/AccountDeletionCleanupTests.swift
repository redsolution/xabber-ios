import XCTest
import RealmSwift
@testable import xabber

final class AccountDeletionCleanupTests: XCTestCase {
    func testFinalCleanupRemovesRemainingOwnerRowsAndPreservesOtherAccountAndDeviceSettings() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "AccountDeletionRemaining-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let owner = "removed-\(UUID().uuidString.lowercased())@example.test"
        let otherOwner = "retained-\(UUID().uuidString.lowercased())@example.test"
        let removedRows = remainingRows(owner: owner)
        let retainedRows = remainingRows(owner: otherOwner)
        let deviceSettings = NotifyManagerStorage()
        deviceSettings.showMessageNotify = false
        try realm.write {
            realm.add(removedRows + retainedRows)
            realm.add(deviceSettings)
        }
        let finalStep = try XCTUnwrap(AccountDeletionStorageCleanupStep.defaultSteps.last)

        try realm.write { try finalStep.perform(owner) }

        for row in removedRows {
            XCTAssertTrue(row.isInvalidated, "Final account cleanup must remove \(type(of: row))")
        }
        for row in retainedRows {
            XCTAssertFalse(row.isInvalidated, "Another account's \(type(of: row)) must remain")
            XCTAssertEqual(row.value(forKey: "owner") as? String, otherOwner)
        }
        XCTAssertFalse(deviceSettings.isInvalidated)
        XCTAssertFalse(deviceSettings.showMessageNotify)
    }

    func testMessageCleanupRemovesPrivateAttachmentsTemporaryStanzasAndHistoryForDeletedOwnerOnly() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "AccountDeletionMessages-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let owner = "removed-\(UUID().uuidString.lowercased())@example.test"
        let otherOwner = "retained-\(UUID().uuidString.lowercased())@example.test"
        let removedRows = messageRows(owner: owner)
        let retainedRows = messageRows(owner: otherOwner)
        try realm.write { realm.add(removedRows + retainedRows) }

        try realm.write {
            for step in AccountDeletionStorageCleanupStep.defaultSteps
            where step.kind == .messages || step.kind == .recentChats {
                try step.perform(owner)
            }
        }

        for row in removedRows {
            XCTAssertTrue(row.isInvalidated, "\(type(of: row)) must be removed with the account")
        }
        for row in retainedRows {
            XCTAssertFalse(row.isInvalidated, "Another account's \(type(of: row)) must remain")
            XCTAssertEqual(row.value(forKey: "owner") as? String, otherOwner)
        }
    }

    func testAccountCleanupRemovesOwnVCardAvatarsAndQuotaWhilePreservingOtherAccount() throws {
        try XCTSkipUnless(HostedXCTestIsolationPolicy.isEnabled(environment: ProcessInfo.processInfo.environment),
            "Account credential cleanup must use the isolated hosted-test service")
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "AccountDeletionProfile-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let owner = "removed-\(UUID().uuidString.lowercased())@example.test"
        let otherOwner = "retained-\(UUID().uuidString.lowercased())@example.test"
        let removedRows = profileRows(owner: owner)
        let retainedRows = profileRows(owner: otherOwner)
        try realm.write { realm.add(removedRows + retainedRows) }

        try realm.write {
            for step in AccountDeletionStorageCleanupStep.defaultSteps
            where step.kind == .account || step.kind == .vCards {
                try step.perform(owner)
            }
        }

        for row in removedRows {
            XCTAssertTrue(row.isInvalidated, "\(type(of: row)) must be removed with the account")
        }
        for row in retainedRows {
            XCTAssertFalse(row.isInvalidated, "Another account's \(type(of: row)) must remain")
        }
        XCTAssertEqual(realm.objects(AccountStorageItem.self).map(\.jid), [otherOwner])
    }

    private func messageRows(owner: String) -> [Object] {
        let rows: [Object] = [
            MessageStorageItem(),
            MessageMediaAttachmentStorageItem(),
            TemporaryMessageStanzaStorageItem(),
            ChatLocalHistoryIndexStorageItem(),
            ConversationArchiveCoverageStorageItem(),
            RegularChatArchiveSyncStateStorageItem()
        ]
        for (index, row) in rows.enumerated() {
            row.setValue("\(owner):\(index)", forKey: "primary")
            row.setValue(owner, forKey: "owner")
        }
        return rows
    }

    private func remainingRows(owner: String) -> [Object] {
        let rows: [Object] = [
            PreaprovedSubscribtionStorageItem(),
            RosterGroupStorageItem(),
            RosterDisplayNameStorageItem(),
            ClientDiscoStorageItem(),
            BotStartReceipt(),
            BotKeyboardReplyReceipt(),
            BotReplyKeyboardBoundary(),
            BotCorrectionCheckpoint(),
            BotCorrectionEvent(),
            ShowedNotificationRequests(),
            XMPPMessageScheduleStorageItem(),
            XMPPAbuseConfigStorageItem(),
            XMPPAbuseReportStorageItem(),
            UINotificationStorageItem(),
            NotifyPersonalStorageItem()
        ]
        for (index, row) in rows.enumerated() {
            if row.objectSchema.properties.contains(where: { $0.name == "primary" }) {
                row.setValue("\(owner):\(index)", forKey: "primary")
            }
            row.setValue(owner, forKey: "owner")
        }
        return rows
    }

    private func profileRows(owner: String) -> [Object] {
        let account = AccountStorageItem()
        account.jid = owner
        let profile = vCardStorageItem()
        profile.jid = owner
        profile.owner = owner
        profile.fn = "Private display name"
        let avatar = AvatarStorageItem()
        avatar.primary = AvatarStorageItem.genPrimary(jid: owner, owner: owner)
        avatar.jid = owner
        avatar.owner = owner
        avatar.imageOriginal = "file:///private-avatar.png"
        let quota = AccountQuotaStorageItem()
        quota.primary = AccountQuotaStorageItem.genPrimary(jid: owner)
        quota.jid = owner
        quota.totalBytes = 1234
        return [account, profile, avatar, quota]
    }

    func testDiagnosticsRecordsStartAndFinishForAccountDeletion() {
        var clock = FakeAccountDeletionClock(times: [10, 11, 13, 16])
        var events: [AccountDeletionDiagnosticsEvent] = []
        let recorder = AccountDeletionDiagnosticsRecorder(
            clock: { clock.next() },
            sink: { events.append($0) }
        )

        var session = recorder.begin(
            jid: "delete@example.com",
            hard: true,
            invokedOnMainThread: true
        )
        session.markPreRealmCleanupFinished()
        session.markRealmWriteFinished()
        session.finish()

        XCTAssertEqual(events.map(\.name), [.started, .finished])
        XCTAssertEqual(events.last?.totalDurationMs, 6000)
        XCTAssertEqual(events.last?.preRealmCleanupMs, 1000)
        XCTAssertEqual(events.last?.realmWriteMs, 2000)
        XCTAssertEqual(events.last?.postCleanupMs, 3000)
    }

    func testDiagnosticsRecordMainThreadInvocation() {
        var clock = FakeAccountDeletionClock(times: [1, 2])
        var events: [AccountDeletionDiagnosticsEvent] = []
        let recorder = AccountDeletionDiagnosticsRecorder(
            clock: { clock.next() },
            sink: { events.append($0) }
        )

        var session = recorder.begin(
            jid: "background-delete@example.com",
            hard: true,
            invokedOnMainThread: false
        )
        session.finish()

        XCTAssertEqual(events.first?.name, .started)
        XCTAssertEqual(events.last?.name, .finished)
        XCTAssertEqual(events.first?.invokedOnMainThread, false)
        XCTAssertEqual(events.last?.invokedOnMainThread, false)
    }

    func testDiagnosticsCanUseFakeTimingWithoutLargeRealmDataset() {
        var clock = FakeAccountDeletionClock(times: [100, 100.125, 100.5, 101.25])
        var events: [AccountDeletionDiagnosticsEvent] = []
        let recorder = AccountDeletionDiagnosticsRecorder(
            clock: { clock.next() },
            sink: { events.append($0) }
        )

        var session = recorder.begin(
            jid: "timed-delete@example.com",
            hard: true,
            invokedOnMainThread: true
        )
        session.markPreRealmCleanupFinished()
        session.markRealmWriteFinished()
        session.finish()

        XCTAssertEqual(events.last?.preRealmCleanupMs, 125)
        XCTAssertEqual(events.last?.realmWriteMs, 375)
        XCTAssertEqual(events.last?.postCleanupMs, 750)
        XCTAssertEqual(events.last?.totalDurationMs, 1250)
    }

    func testHardFlagIsPreservedThroughDiagnostics() {
        var clock = FakeAccountDeletionClock(times: [10, 11])
        var events: [AccountDeletionDiagnosticsEvent] = []
        let recorder = AccountDeletionDiagnosticsRecorder(
            clock: { clock.next() },
            sink: { events.append($0) }
        )

        var session = recorder.begin(
            jid: "soft-delete@example.com",
            hard: false,
            invokedOnMainThread: true
        )
        session.finish()

        XCTAssertEqual(events.map(\.hard), [false, false])
    }

    func testDiagnosticsRecordFailureStageAndStorageThread() {
        var clock = FakeAccountDeletionClock(times: [1, 2, 5, 6])
        var events: [AccountDeletionDiagnosticsEvent] = []
        let recorder = AccountDeletionDiagnosticsRecorder(
            clock: { clock.next() },
            sink: { events.append($0) }
        )

        var session = recorder.begin(
            jid: "failed-delete@example.com",
            hard: true,
            invokedOnMainThread: true
        )
        session.markPreRealmCleanupFinished()
        session.markRealmWriteFinished(invokedOnMainThread: false)
        session.fail(stage: .storageCleanup)

        XCTAssertEqual(events.map(\.name), [.started, .failed])
        XCTAssertEqual(events.last?.succeeded, false)
        XCTAssertEqual(events.last?.failedStage, .storageCleanup)
        XCTAssertEqual(events.last?.storageInvokedOnMainThread, false)
        XCTAssertEqual(events.last?.preRealmCleanupMs, 1000)
        XCTAssertEqual(events.last?.realmWriteMs, 3000)
    }

    func testHardFalseKeepsSoftClosePolicy() {
        XCTAssertTrue(AccountDeletionUIActionClosePolicy.closeSoftFlag(hard: false))
        XCTAssertFalse(AccountDeletionUIActionClosePolicy.closeSoftFlag(hard: true))
    }

    private final class DeletionReceipts: PasscodeSecretStorage {
        var entries = [String: Data]()
        var unavailable = false
        func read(_ key: String) throws -> Data? {
            if unavailable { throw PasscodeCredentialStore.Error.storageUnavailable }
            return entries[key]
        }
        func write(_ data: Data, for key: String) throws {
            if unavailable { throw PasscodeCredentialStore.Error.storageUnavailable }
            entries[key] = data
        }
        func remove(_ key: String) throws { entries[key] = nil }
    }

    func testEmptyOrUnavailableAccountStoreDoesNotAuthorizeCredentialDeletion() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: "empty-\(UUID())"))
        let receipts = DeletionReceipts()
        receipts.unavailable = true
        let journal = AccountCredentialDeletionJournal(store: receipts)
        try journal.resume(in: realm, removeCredentials: { _ in XCTFail() }, clearLock: { XCTFail() })
        XCTAssertEqual(AccountManager.shared.accountStorePresence(recoveringDeletions: true, openRealm: {
            throw CocoaError(.fileReadNoPermission)
        }), .unavailable)
        let previous = Realm.Configuration.defaultConfiguration
        defer { Realm.Configuration.defaultConfiguration = previous }
        // A read-only file cannot commit a receipt. Do not attempt to open it for recovery.
        var invalid = Realm.Configuration(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID()).realm"))
        invalid.readOnly = true
        Realm.Configuration.defaultConfiguration = invalid
        XCTAssertEqual(AccountManager.shared.accountStorePresence(recoveringDeletions: true), .unavailable)
        let jid = "offline-\(UUID().uuidString.lowercased())@example.test"
        let creation = AccountManager.shared.create(jid: jid, password: "fixture", nickname: nil, isFromRegister: false)
        XCTAssertEqual(creation, .accountStoreUnavailable)
        XCTAssertNil(AccountManager.shared.find(for: jid))
    }

    func testUncommittedLogoutPreservesAuthenticationAndOMEMOAndRejectsAnOldGeneration() throws {
        try XCTSkipUnless(HostedXCTestIsolationPolicy.isEnabled(environment: ProcessInfo.processInfo.environment))
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "rollback-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let account = AccountStorageItem()
        let jid = "rollback-\(UUID().uuidString.lowercased())@example.test"
        account.jid = jid
        try realm.write { realm.add(account) }
        let store = PasscodeKeychainStorage()
        let credentials = CredentialsManager.shared
        defer { try? store.remove(jid); try? credentials.removeOMEMO2State(for: jid) }
        try store.write(Data([1]), for: jid)
        try credentials.setOMEMO2State(Data([2]), for: jid)
        let receipts = DeletionReceipts()
        let journal = AccountCredentialDeletionJournal(store: receipts)
        let generation = account.createdAt
        XCTAssertThrowsError(try journal.commit(in: realm, jid: jid, createdAt: generation.addingTimeInterval(-1)) {
            XCTFail("An old logout must not remove a newer account")
        })
        receipts.unavailable = true
        var attempted = false
        XCTAssertThrowsError(try journal.commit(in: realm, jid: jid, createdAt: generation) {
            for step in AccountDeletionStorageCleanupStep.defaultSteps where step.kind == .account || step.kind == .omemo {
                try step.perform(jid)
            }
            attempted = true
        })
        XCTAssertTrue(attempted)
        XCTAssertFalse(account.isInvalidated)
        XCTAssertTrue(realm.objects(PendingAccountCredentialDeletion.self).isEmpty)
        XCTAssertEqual(try store.read(jid), Data([1]))
        XCTAssertEqual(try credentials.getOMEMO2State(for: jid), Data([2]))
    }

    @MainActor
    func testAccountManagerResumesOnlyCommittedCredentialDeletionOnNextLaunch() throws {
        try XCTSkipUnless(HostedXCTestIsolationPolicy.isEnabled(environment: ProcessInfo.processInfo.environment))
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "recovery-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let store = PasscodeKeychainStorage()
        let credentials = CredentialsManager.shared
        let jid = "old-\(UUID().uuidString.lowercased())@example.test"
        let other = "kept-" + jid
        let removed = AccountStorageItem()
        removed.jid = jid
        let retained = AccountStorageItem()
        retained.jid = other
        retained.enabled = false
        try realm.write { realm.add([removed, retained]) }
        defer {
            for id in [jid, other] {
                try? store.remove(id)
                try? credentials.removeOMEMO2State(for: id)
            }
        }
        for id in [jid, other] {
            try store.write(Data([1]), for: id)
            try credentials.setOMEMO2State(Data([2]), for: id)
        }
        let oldStorage = try XabberOMEMO2Storage(owner: jid)
        let scheduled = ScheduledMessageListItem(scheduledId: "pending", deliverAt: Date(), status: .pending,
            bodyPreview: "fixture", owner: jid, conversation: other, conversationType: .regular, messageXML: "<message/>")
        let actions = ScheduledMessageActionJournal.shared
        XCTAssertTrue(actions.begin(item: scheduled, action: .sendNow))
        defer { actions.remove(item: scheduled) }
        let otherNode = [jid, "xabberAccountToken"].prp()
        try credentials.storePushCredentials(node: otherNode, jid: other, host: "example.test",
            secret: "fixture", service: "push.example.test", jwt: "fixture")
        defer { credentials.removePushCredentials(for: otherNode) }
        try AccountCredentialDeletionJournal(store: store).commit(
            in: realm, jid: jid, createdAt: removed.createdAt
        ) { realm.delete(removed) }

        XCTAssertNotNil(try store.read(jid))
        XCTAssertNotNil(try credentials.getOMEMO2State(for: jid))
        XCTAssertEqual(AccountManager.shared.accountStorePresence(recoveringDeletions: true), .hasAccounts)
        XCTAssertNil(try store.read(jid))
        XCTAssertNil(try credentials.getOMEMO2State(for: jid))
        XCTAssertEqual(try store.read(other), Data([1]))
        XCTAssertEqual(try credentials.getOMEMO2State(for: other), Data([2]))
        XCTAssertNil(actions.record(for: scheduled))
        XCTAssertThrowsError(try oldStorage.prepare(deviceID: 47, preKeyCount: 1))
        XCTAssertNil(try credentials.getOMEMO2State(for: jid))
        let replacement = try XabberOMEMO2Storage(owner: jid)
        _ = try replacement.prepare(deviceID: 48, preKeyCount: 1)
        XCTAssertThrowsError(try oldStorage.removeAllState())
        XCTAssertEqual(try replacement.validatedLocalDeviceID(), 48)
        XCTAssertEqual(try credentials.getPushCredentials(for: otherNode).jid, other)
        XCTAssertTrue(realm.objects(PendingAccountCredentialDeletion.self).isEmpty)
    }

    func testInterruptedLogoutRetriesOnlyItsOwnerAndClearsLockOnlyForLastAccount() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: "retry-\(UUID())"))
        let first = AccountStorageItem()
        first.jid = "one@example.test"
        let second = AccountStorageItem()
        second.jid = "two@example.test"
        second.enabled = false
        try realm.write { realm.add([first, second]) }
        let receipts = DeletionReceipts()
        let journal = AccountCredentialDeletionJournal(store: receipts)
        var removed: [String] = []
        var clears = 0
        try journal.commit(in: realm, jid: first.jid, createdAt: first.createdAt) { realm.delete(first) }
        receipts.unavailable = true
        XCTAssertThrowsError(try journal.resume(in: realm, removeCredentials: { _ in XCTFail() }, clearLock: { XCTFail() }))
        receipts.unavailable = false
        XCTAssertThrowsError(try journal.resume(in: realm, removeCredentials: { _ in
            throw PasscodeCredentialStore.Error.storageUnavailable
        }, clearLock: { XCTFail() }))
        XCTAssertEqual(realm.objects(PendingAccountCredentialDeletion.self).count, 1)
        let afterRestart = AccountCredentialDeletionJournal(store: receipts)
        try afterRestart.resume(in: realm, removeCredentials: { removed.append($0) }, clearLock: { clears += 1 })
        XCTAssertEqual(removed, ["one@example.test"])
        XCTAssertEqual(clears, 0)
        try journal.commit(in: realm, jid: second.jid, createdAt: second.createdAt) { realm.delete(second) }
        for _ in 1...2 {
            try afterRestart.resume(in: realm, removeCredentials: { removed.append($0) }, clearLock: { clears += 1 })
        }
        XCTAssertEqual(removed, ["one@example.test", "two@example.test"])
        XCTAssertEqual(clears, 1)
        XCTAssertTrue(receipts.entries.isEmpty)
        XCTAssertTrue(realm.objects(PendingAccountCredentialDeletion.self).isEmpty)
    }

    func testRestoredRealmOrSameJIDReloginCannotReplayPreviousLogout() throws {
        for rejoined in [false, true] {
            let realm = try Realm(configuration: .init(inMemoryIdentifier: "rejoin-\(UUID())"))
            let account = AccountStorageItem()
            let jid = "rejoined@example.test"
            account.jid = jid
            try realm.write { realm.add(account) }
            let receipts = DeletionReceipts()
            let journal = AccountCredentialDeletionJournal(store: receipts)
            try journal.commit(in: realm, jid: jid, createdAt: account.createdAt) { realm.delete(account) }
            if rejoined {
                let fresh = AccountStorageItem()
                fresh.jid = jid
                try realm.write { realm.add(fresh) }
            } else {
                receipts.entries = receipts.entries.mapValues { _ in Data(UUID().uuidString.utf8) }
            }
            try journal.resume(in: realm, removeCredentials: { _ in XCTFail() }, clearLock: { XCTFail() })
            XCTAssertTrue(realm.objects(PendingAccountCredentialDeletion.self).isEmpty)
            if !rejoined { XCTAssertEqual(receipts.entries.count, 1) }
        }
    }

    func testApplicationLockSurvivesDeletionWhileStoredAccountRemains() {
        XCTAssertFalse(
            AccountDeletionCredentialCleanupPolicy.shouldClearApplicationLock(
                remainingStoredAccountCount: 1
            )
        )
        XCTAssertTrue(
            AccountDeletionCredentialCleanupPolicy.shouldClearApplicationLock(
                remainingStoredAccountCount: 0
            )
        )
    }

    func testDiagnosticLineDoesNotExposeSecretMaterial() {
        let event = AccountDeletionDiagnosticsEvent(
            name: .finished,
            jid: "safe@example.com",
            hard: true,
            invokedOnMainThread: true,
            totalDurationMs: 10,
            preRealmCleanupMs: 2,
            realmWriteMs: 7,
            postCleanupMs: 1
        )
        let line = event.diagnosticLine()
        let lowercasedLine = line.lowercased()

        XCTAssertTrue(line.contains("event=account_deletion_finished"))
        XCTAssertTrue(line.contains("stream=account-delete"))
        XCTAssertFalse(lowercasedLine.contains("password"))
        XCTAssertFalse(lowercasedLine.contains("credential"))
        XCTAssertFalse(lowercasedLine.contains("privatekey"))
        XCTAssertFalse(lowercasedLine.contains("provisioning"))
    }
}

private struct FakeAccountDeletionClock {
    private var times: [TimeInterval]

    init(times: [TimeInterval]) {
        self.times = times
    }

    mutating func next() -> TimeInterval {
        if times.isEmpty {
            return 0
        }
        return times.removeFirst()
    }
}
