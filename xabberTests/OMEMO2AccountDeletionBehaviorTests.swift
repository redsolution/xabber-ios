import Foundation
import RealmSwift
import Security
import XCTest
@testable import xabber

final class OMEMO2AccountDeletionBehaviorTests: XCTestCase {
    func testAccountCredentialRemovalDeletesOnlyKnownKeysForExactOwner() throws {
        try XCTSkipUnless(HostedXCTestIsolationPolicy.isEnabled(environment: ProcessInfo.processInfo.environment))
        let owner = "local_\(UUID().uuidString.lowercased())@example.test"
        let otherOwner = "other_\(owner)"
        let credentials = CredentialsManager.shared
        let previous = credentials.getItem(for: owner)
        let retained = credentials.getItem(for: otherOwner)

        func knownKeys(_ jid: String) -> [String] {
            [jid] + [
                "password", "token", "secret", "counter", "validation_key", "stream-management-credential-epoch",
                "xabberAccountUUID", "xabberAccountLinked", "xabberAccountToken", "xabberAccountTokenExpire",
                "xabberDeviceId", "pushEndpointRegistration", "deviceId", "registrationId",
                "identityKeyPublicKey", "identityKeyPrivateKey", "7_preKeySerializedData",
                "123456_signedPreKeySerializedData", "urn:xmpp:omemo:2_state-v1",
                "urn:xmpp:omemo:2_xabbercryptoswift-state-v2", "urn:xmpp:omemo:2_scheduled-preview-key-v1"
            ].map { [jid, $0].prp() }
        }
        let removed = knownKeys(owner)
        let preserved = knownKeys(otherOwner) + [
            "\(owner).other_password", "\(owner)_unknown", "\(owner)_secret_backup",
            "\(owner)_7_extra_preKeySerializedData", "\(owner)_001_signedPreKeySerializedData",
            "\(owner)_urn:xmpp:omemo:2_future", "unrelated-\(UUID())"
        ]
        let entries = (removed + preserved).map { key in
            accountQuery(key, wrapped: !key.contains("urn:xmpp:omemo:2"))
        }
        defer { entries.forEach { SecItemDelete($0 as CFDictionary) } }
        for entry in entries { try insertCredential(entry) }

        try credentials.removeAccountCredentials(for: owner)
        try credentials.removeAccountCredentials(for: owner)

        for (index, key) in (removed + preserved).enumerated() {
            XCTAssertEqual(SecItemCopyMatching(entries[index] as CFDictionary, nil),
                           index < removed.count ? errSecItemNotFound : errSecSuccess, key)
        }
        XCTAssertTrue(previous.isInvalidate)
        XCTAssertFalse(credentials.getItem(for: owner) === previous)
        XCTAssertTrue(credentials.getItem(for: otherOwner) === retained)
    }

    func testAccountCredentialRemovalRecognizesPushOwnerWithoutTrustingNodeName() throws {
        try XCTSkipUnless(HostedXCTestIsolationPolicy.isEnabled(environment: ProcessInfo.processInfo.environment))
        let owner = "push-\(UUID().uuidString.lowercased())@example.test"
        let other = "other-\(owner)"
        let cached = CredentialsManager.shared.getItem(for: owner)
        let removed = accountQuery("node-\(UUID())", wrapped: true)
        let retained = accountQuery("\(owner)_token", wrapped: true)
        let retainedEpoch = accountQuery("\(owner)_stream-management-credential-epoch", wrapped: true)
        let unknown = accountQuery("\(owner)_unknown", wrapped: true)
        defer { [removed, retained, retainedEpoch, unknown].forEach { SecItemDelete($0 as CFDictionary) } }
        for (query, jid) in [(removed, owner), (retained, other), (retainedEpoch, other)] {
            let record = PushCredentialRecord(host: "example.test", secret: "fixture", jid: jid,
                                              service: "push.example.test", jwt: "fixture")
            try insertCredential(query, data: JSONEncoder().encode(record), accessibility: kSecAttrAccessibleAfterFirstUnlock)
        }
        try insertCredential(unknown, data: JSONEncoder().encode(["jid": owner]),
                             accessibility: kSecAttrAccessibleAfterFirstUnlock)

        try CredentialsManager.shared.removeAccountCredentials(for: owner)

        XCTAssertTrue(cached.isInvalidate)
        XCTAssertEqual(SecItemCopyMatching(removed as CFDictionary, nil), errSecItemNotFound)
        XCTAssertEqual(SecItemCopyMatching(retained as CFDictionary, nil), errSecSuccess)
        XCTAssertEqual(SecItemCopyMatching(retainedEpoch as CFDictionary, nil), errSecSuccess)
        XCTAssertEqual(SecItemCopyMatching(unknown as CFDictionary, nil), errSecSuccess)
    }

    func testAccountCredentialRemovalRejectsMissingOwnerAndInstallationKeyNames() throws {
        try XCTSkipUnless(HostedXCTestIsolationPolicy.isEnabled(environment: ProcessInfo.processInfo.environment))
        for invalidOwner in ["", "time_signature", "@example.test", "abc@example.test/resource"] {
            XCTAssertThrowsError(try CredentialsManager.shared.removeAccountCredentials(for: invalidOwner))
        }
    }

    func testReentryAfterLogoutPreservesForeignPushRecordsNamedLikeLoginKeys() throws {
        try XCTSkipUnless(HostedXCTestIsolationPolicy.isEnabled(environment: ProcessInfo.processInfo.environment))
        let owner = "reentry-\(UUID().uuidString.lowercased())@example.test"
        let other = "other-\(owner)"
        let credentials = CredentialsManager.shared
        let record = PushCredentialRecord(host: "example.test", secret: "fixture", jid: other,
                                          service: "push.example.test", jwt: "fixture")
        let unrelated = accountQuery("\(other)_secret", wrapped: true)
        let unrelatedNode = accountQuery("node-\(UUID())", wrapped: true)
        let password = accountQuery("\(owner)_password", wrapped: true)
        defer { [unrelated, unrelatedNode, password].forEach { SecItemDelete($0 as CFDictionary) } }
        try insertCredential(unrelated)
        try insertCredential(unrelatedNode, data: JSONEncoder().encode(record), accessibility: kSecAttrAccessibleAfterFirstUnlock)
        try insertCredential(password)
        XCTAssertTrue(credentials.canWriteLoginCredentials(for: owner))
        try credentials.removeAccountCredentials(for: owner)

        for node in [owner, "\(owner)_token", "\(owner)_password", "\(owner)_stream-management-credential-epoch"] {
            let collision = accountQuery(node, wrapped: true)
            defer { SecItemDelete(collision as CFDictionary) }
            try insertCredential(collision, data: JSONEncoder().encode(record), accessibility: kSecAttrAccessibleAfterFirstUnlock)
            try credentials.removeAccountCredentials(for: owner)
            guard !credentials.canWriteLoginCredentials(for: owner) else {
                return XCTFail("Login must stop before touching a push registration")
            }
            XCTAssertEqual(AccountManager.shared.create(jid: owner, password: "fixture", nickname: nil,
                                                        isFromRegister: false), .accountStoreUnavailable)
            XCTAssertNil(AccountManager.shared.find(for: owner))
            XCTAssertEqual(try credentials.getPushCredentials(for: node).jid, other)
        }
        XCTAssertTrue(credentials.canWriteLoginCredentials(for: owner))
    }

    private func accountQuery(_ key: String, wrapped: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: CredentialsManager.uniqueServiceName(),
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: false
        ]
        if wrapped {
            query[kSecAttrAccount as String] = Data(key.utf8)
            query[kSecAttrGeneric as String] = Data(key.utf8)
        }
        return query
    }

    private func insertCredential(_ query: [String: Any], data: Data = Data("fixture".utf8),
                                  accessibility: CFString = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly) throws {
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = accessibility
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw CredentialsManager.OMEMO2KeychainError.operationFailed(status) }
    }

    func testAccountCryptoRemovalPropagatesProtectedStateFailureAndRollsBackCallerTransaction() throws {
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: "omemo-removal-failure-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let owner = "removed-\(UUID().uuidString.lowercased())@example.test"
        let otherOwner = "retained-\(UUID().uuidString.lowercased())@example.test"
        let removedRows = rows(owner: owner)
        let retainedRows = rows(owner: otherOwner)
        try realm.write { realm.add(removedRows + retainedRows) }
        let optOut = try XCTUnwrap(removedRows.last as? OMEMO2OptOutStorageItem)
        let originalReason = optOut.reason
        var protectedRemovalOwners: [String] = []

        XCTAssertThrowsError(try realm.write {
            optOut.reason = "must roll back"
            try OmemoManager.removeAccountData(
                for: owner,
                commitTransaction: false,
                removeProtectedState: { suppliedOwner in
                    protectedRemovalOwners.append(suppliedOwner)
                    throw ProtectedStateDeletionFailure.rejected
                }
            )
        }) { error in
            XCTAssertEqual(error as? ProtectedStateDeletionFailure, .rejected)
        }

        XCTAssertEqual(protectedRemovalOwners, [owner])
        XCTAssertFalse(realm.isInWriteTransaction)
        XCTAssertEqual(optOut.reason, originalReason)
        for row in removedRows + retainedRows {
            XCTAssertFalse(row.isInvalidated, "A failed credential deletion must preserve \(type(of: row))")
        }
        XCTAssertEqual(realm.objects(OMEMO2OptOutStorageItem.self).filter("owner == %@", otherOwner).count, 1)
    }

    func testCommittedAccountCryptoRemovalDeletesOnlyItsOwnProjectionsAndBothProtectedGenerations() throws {
        try checkRemoval(commitTransaction: true)
    }

    func testAccountCryptoRemovalInsideCallerTransactionPreservesTransactionAndOtherOwner() throws {
        try checkRemoval(commitTransaction: false)
    }

    private func checkRemoval(commitTransaction: Bool) throws {
        try XCTSkipUnless(HostedXCTestIsolationPolicy.isEnabled(environment: ProcessInfo.processInfo.environment),
            "Real Keychain deletion must use the isolated hosted-test service")
        let previous = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = Realm.Configuration(inMemoryIdentifier: "omemo-removal-\(UUID())")
        defer { Realm.Configuration.defaultConfiguration = previous }
        let realm = try WRealm.safe()
        let owner = "removed-\(UUID().uuidString.lowercased())@example.test"
        let otherOwner = "retained-\(UUID().uuidString.lowercased())@example.test"
        let credentials = CredentialsManager.shared
        defer {
            for jid in [owner, otherOwner] {
                try? credentials.removeOMEMO2State(for: jid)
                credentials.removeIdentityKey(for: jid)
                credentials.removeDeviceId(for: jid)
                credentials.removePreKey(for: jid, id: 7)
                credentials.removeSignedPreKey(for: jid, id: 1)
            }
        }
        for jid in [owner, otherOwner] {
            try credentials.setOMEMO2State(Data("native:\(jid)".utf8), for: jid)
            var retired = retiredQuery(jid)
            retired[kSecValueData as String] = Data("retired:\(jid)".utf8)
            retired[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            XCTAssertEqual(SecItemAdd(retired as CFDictionary, nil), errSecSuccess)
            credentials.setIdentityKey(for: jid, publicKey: Data([1, 2]), privateKey: Data([3, 4]))
            credentials.setDeviceId(42, for: jid)
            credentials.setRegistrationId(84, for: jid)
            credentials.setPreKey(for: jid, id: 7, key: Data([5, 6]))
            credentials.setSignedPreKey(for: jid, id: 1, key: Data([7, 8]))
        }
        let removedRows = rows(owner: owner)
        let retainedRows = rows(owner: otherOwner)
        try realm.write { realm.add(removedRows + retainedRows) }
        let retainedPrimaryKeys = retainedRows.map { $0.value(forKey: "primary") as! String }
        // Verify that all credential families were actually admitted before
        // deletion; an unavailable write cannot create a vacuous success.
        for jid in [owner, otherOwner] {
            XCTAssertEqual(try credentials.getOMEMO2State(for: jid), Data("native:\(jid)".utf8))
            XCTAssertEqual(try credentials.getRetiredOMEMO2StateForPolicyMigration(for: jid), Data("retired:\(jid)".utf8))
            XCTAssertEqual(credentials.getIdentityKeyPublicKey(for: jid), Data([1, 2]))
            XCTAssertEqual(credentials.getIdentityKeyPrivateKey(for: jid), Data([3, 4]))
            XCTAssertEqual(credentials.getDeviceId(for: jid), 42)
            XCTAssertEqual(credentials.getRegistrationId(for: jid), 84)
            XCTAssertEqual(credentials.getPreKey(for: jid, id: 7), Data([5, 6]))
            XCTAssertEqual(credentials.getSignedPreKey(for: jid, id: 1), Data([7, 8]))
        }

        if commitTransaction {
            OmemoManager.remove(for: owner, commitTransaction: true)
            XCTAssertFalse(realm.isInWriteTransaction)
        } else {
            try realm.write {
                OmemoManager.remove(for: owner, commitTransaction: false)
                XCTAssertTrue(realm.isInWriteTransaction)
                // The caller still owns the transaction after crypto cleanup.
                (retainedRows.last as! OMEMO2OptOutStorageItem).reason = "caller completed"
            }
        }

        for row in removedRows {
            XCTAssertTrue(row.isInvalidated, "\(type(of: row)) must be removed with the account")
        }
        for (index, row) in retainedRows.enumerated() {
            XCTAssertFalse(row.isInvalidated, "The same peer/device under another owner must remain")
            XCTAssertEqual(row.value(forKey: "primary") as? String, retainedPrimaryKeys[index])
            XCTAssertEqual(row.value(forKey: "owner") as? String, otherOwner)
        }
        XCTAssertEqual(realm.objects(OMEMO2OptOutStorageItem.self).filter("owner == %@", owner).count, 0)
        XCTAssertEqual(realm.objects(OMEMO2OptOutStorageItem.self).filter("owner == %@", otherOwner).count, 1)
        if !commitTransaction {
            XCTAssertEqual(realm.objects(OMEMO2OptOutStorageItem.self).filter("owner == %@", otherOwner).first?.reason,
                "caller completed")
        }
        XCTAssertNil(try credentials.getOMEMO2State(for: owner))
        XCTAssertNil(try credentials.getRetiredOMEMO2StateForPolicyMigration(for: owner))
        XCTAssertNil(credentials.getIdentityKeyPublicKey(for: owner))
        XCTAssertNil(credentials.getIdentityKeyPrivateKey(for: owner))
        XCTAssertNil(credentials.getDeviceId(for: owner))
        XCTAssertNil(credentials.getRegistrationId(for: owner))
        XCTAssertNil(credentials.getPreKey(for: owner, id: 7))
        XCTAssertNil(credentials.getSignedPreKey(for: owner, id: 1))
        XCTAssertEqual(try credentials.getOMEMO2State(for: otherOwner), Data("native:\(otherOwner)".utf8))
        XCTAssertEqual(try credentials.getRetiredOMEMO2StateForPolicyMigration(for: otherOwner), Data("retired:\(otherOwner)".utf8))
        XCTAssertEqual(credentials.getIdentityKeyPublicKey(for: otherOwner), Data([1, 2]))
        XCTAssertEqual(credentials.getIdentityKeyPrivateKey(for: otherOwner), Data([3, 4]))
        XCTAssertEqual(credentials.getDeviceId(for: otherOwner), 42)
        XCTAssertEqual(credentials.getRegistrationId(for: otherOwner), 84)
        XCTAssertEqual(credentials.getPreKey(for: otherOwner, id: 7), Data([5, 6]))
        XCTAssertEqual(credentials.getSignedPreKey(for: otherOwner, id: 1), Data([7, 8]))
        // Repeated teardown remains harmless for the surviving account.
        if commitTransaction { OmemoManager.remove(for: owner, commitTransaction: true) }
        else { try realm.write { OmemoManager.remove(for: owner, commitTransaction: false) } }
        XCTAssertEqual(try credentials.getOMEMO2State(for: otherOwner), Data("native:\(otherOwner)".utf8))
        XCTAssertTrue(retainedRows.allSatisfy { !$0.isInvalidated })
    }

    private func rows(owner: String) -> [Object] {
        let peer = "same-peer@example.test"
        let identity = SignalIdentityStorageItem()
        identity.deviceId = 42
        identity.cryptoBackend = XabberOMEMO2Storage.backend
        identity.protocolProfile = XabberOMEMO2Storage.profile
        let device = SignalDeviceStorageItem()
        device.deviceId = 42
        device.state = .trusted
        let preKey = SignalPreKeysStorageItem()
        preKey.deviceId = 42
        preKey.pkId = 7
        let session = SessionRecordStorageItem()
        session.deviceId = 42
        session.record = Data([9])
        let list = OMEMO2DeviceListStorageItem()
        list.isKnown = true
        list.deviceIDs.append(42)
        let trust = SignalTrustedIdentityStoreageItem()
        trust.deviceId = 42
        trust.identity = Data([1, 2])
        let sender = SignalSenderKeyStoreageItem()
        sender.deviceId = 42
        sender.senderKey = Data([10])
        let optOut = OMEMO2OptOutStorageItem()
        optOut.decisionRaw = OMEMO2OptOutPolicy.Decision.pending.rawValue
        optOut.reason = "pending peer request"
        let result: [Object] = [identity, device, preKey, session, list, trust, sender, optOut]
        for (index, row) in result.enumerated() {
            row.setValue(owner, forKey: "owner")
            row.setValue(peer, forKey: "jid")
            row.setValue("\(owner):\(index)", forKey: "primary")
        }
        return result
    }

    private func retiredQuery(_ owner: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: CredentialsManager.uniqueServiceName(),
         kSecAttrAccount as String: [owner, XabberOMEMO2Storage.profile, "state-v1"].prp(),
         kSecAttrSynchronizable as String: false]
    }
}

private enum ProtectedStateDeletionFailure: Error, Equatable {
    case rejected
}
