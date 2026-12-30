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
import RealmSwift

enum XabberRealmSchema {
    /// Schema 20 stores the outer XEP-0313 result ID separately from the
    /// protocol stanza ID. Schema 21 adds a signed numeric projection of the
    /// raw stanza ID for XEP-SYNC unread-boundary lookups; only current-session
    /// MAM persistence proof can authorize UI. Schema 22 marks legacy Signal
    /// bundles and sessions before the separate OMEMO2 state is activated.
    /// Schema 23 separates authoritative PEP membership from historical trust.
    /// Schema 24 stores local authentication evidence beside received ciphertext.
    /// Schema 25 adds an account/peer opt-out presentation table. Only the
    /// protected owner aggregate can authorize sends; no history is migrated.
    /// Schema 26 labels the local XabberCryptoSwift public projection. Old
    /// projections remain unmarked; no identity, session or history is imported.
    /// Schema 27 removes UID-derived local order and rebuilds the local index.
    /// Persisted message bodies, opaque identities and crypto state are kept.
    /// Schema 28 added a default-false deferred displayed intent. Schema 29
    /// preserves intermediate schema-28 intents and initializes new metadata.
    /// Schema 30 adds per-message normal marker tracking and acknowledged proof.
    /// Schema 31 adds account-scoped bot identity and command snapshots.
    /// Schema 32 adds durable receipts for bot start actions.
    /// Schema 33 stores versioned keyboard payloads on message references.
    /// Schema 34 stores original callback identity and keyboard revision.
    /// Schema 35 persists account-scoped one-time bot reply admissions.
    /// Schema 36 persists a removed reply keyboard source boundary.
    /// Schema 37 introduces scoped correction checkpoints and their journal.
    /// Schema 38 stores the last accepted sync message and pending first-page proof.
    /// Schema 39 records the provenance of new uploads. Historical gallery entries carry no receipt.
    /// Schema 40 adds optional formatting. Existing drafts continue to load as plain text.
    /// Schema 41 adds an empty logout journal. No existing account implies a pending deletion.
    static let current: UInt64 = 41
}


func makeRealmMigrationConfiguration(
    scheme: UInt64,
    inMemoryIdentifier: String? = nil
) -> Realm.Configuration {
    Realm.Configuration(
//        fileURL: FileManager
//            .default
//            .containerURL(forSecurityApplicationGroupIdentifier: "group.clandestino.shared")?
//            .appendingPathComponent("clandestino.realm"),
//        encryptionKey: Data("absdasdfadsfasdfsadfadsfsadfadsfasddfasdfasdfdfghjfgjfghjfghjgfhjfgjfgjfgjfghjfghhjfgjhfghjadsf".bytes.prefix(64)),
        inMemoryIdentifier: inMemoryIdentifier,
        schemaVersion: scheme,
        
        
        migrationBlock: {
            migration, oldSchemaVersion in
            if oldSchemaVersion < 4 {
                migration.enumerateObjects(ofType: MessageStorageItem.className()) { _, newObject in
                    newObject?["isLocallyHiddenByReport"] = false
                    newObject?["localReportState"] = nil
                    newObject?["lastReportedAt"] = nil
                    newObject?["lastReportReason"] = nil
                    newObject?["reportCount"] = 0
                }
                migration.enumerateObjects(ofType: MessageReferenceStorageItem.className()) { _, newObject in
                    newObject?["isLocallyHiddenByReport"] = false
                    newObject?["localReportState"] = nil
                    newObject?["lastReportedAt"] = nil
                    newObject?["lastReportReason"] = nil
                    newObject?["reportCount"] = 0
                }
                migration.enumerateObjects(ofType: MessageMediaAttachmentStorageItem.className()) { _, newObject in
                    newObject?["isLocallyHiddenByReport"] = false
                    newObject?["localReportState"] = nil
                    newObject?["lastReportedAt"] = nil
                    newObject?["lastReportReason"] = nil
                    newObject?["reportCount"] = 0
                }
                migration.enumerateObjects(ofType: XMPPAbuseReportStorageItem.className()) { _, newObject in
                    newObject?["reportId"] = ""
                    newObject?["createdAt"] = nil
                    newObject?["targetType"] = ""
                    newObject?["reason"] = ""
                    newObject?["comment"] = nil
                    newObject?["state"] = nil
                    newObject?["includeMessageExcerpt"] = false
                    newObject?["messageExcerpt"] = nil
                    newObject?["payload"] = nil
                }
            }
            if oldSchemaVersion < 5 {
                migration.enumerateObjects(ofType: MessageReferenceStorageItem.className()) { _, newObject in
                    newObject?["sensitivityCheckedAt"] = nil
                    newObject?["sensitivityAnalysisFailedAt"] = nil
                    newObject?["sensitivityAnalysisError"] = nil
                    newObject?["sensitivitySource"] = nil
                }
                migration.enumerateObjects(ofType: MessageMediaAttachmentStorageItem.className()) { _, newObject in
                    newObject?["isSensitive"] = false
                    newObject?["isSensitiveChecked"] = false
                    newObject?["sensitivityCheckedAt"] = nil
                    newObject?["sensitivityAnalysisFailedAt"] = nil
                    newObject?["sensitivityAnalysisError"] = nil
                    newObject?["sensitivitySource"] = nil
                }
            }
            if oldSchemaVersion < 6 {
                // RegularChatArchiveSyncStateStorageItem is a new table with default values.
                // Existing LastChatsStorageItem rows remain authoritative until a regular MAM page
                // establishes durable archive bounds for that dialog.
            }
            if oldSchemaVersion < 7 {
                migration.enumerateObjects(ofType: LastChatsStorageItem.className()) { oldObject, newObject in
                    let legacyUnread = max((oldObject?["unread"] as? Int) ?? 0, 0)
                    newObject?["syncUnreadCount"] = legacyUnread
                    newObject?["syncUnreadAfterId"] = oldObject?["lastReadId"] as? String
                    newObject?["syncSnapshotLastArchiveId"] = nil
                    newObject?["runtimeUnreadCount"] = 0
                    newObject?["unread"] = legacyUnread
                }
                migration.enumerateObjects(ofType: MessageStorageItem.className()) { _, newObject in
                    newObject?["unreadCounterBucket_"] = MessageStorageItem.UnreadCounterBucket.none.rawValue
                }
            }
            if oldSchemaVersion < 8 {
                migration.enumerateObjects(ofType: LastChatsStorageItem.className()) { _, newObject in
                    newObject?["lastVisibleMessagePrimary"] = nil
                    newObject?["lastVisibleMessageArchivedId"] = nil
                    newObject?["lastVisibleMessageId"] = nil
                    newObject?["lastVisibleMessageDate"] = nil
                    newObject?["lastVisiblePositionSavedAtLastMessageId"] = nil
                    newObject?["lastVisiblePositionSavedAtSnapshotLastArchiveId"] = nil
                    newObject?["lastVisiblePositionUpdatedAt"] = nil
                }
            }
            if oldSchemaVersion < 9 {
                // OutgoingMessageQueueItem is a new table for durable regular-message replay.
                // Existing recoverable sending messages are reconstructed by MessageManager startup.
            }
            if oldSchemaVersion < 10 {
                // Canonical group storage is intentionally fresh-only. Legacy
                // group invite rows are not converted by the hard-cut contract.
            }
            if oldSchemaVersion < 11 {
                // XMPPMessageScheduleStorageItem is a new table for pending/failed scheduled messages.
                // Existing accounts have no local schedule rows to backfill.
            }
            if oldSchemaVersion < 12 {
                // Realm creates indexes from indexedProperties. The position
                // components are derived only from stable message identity and
                // can be rebuilt safely without changing row identity or order.
                var rowsByConversation: [String: [(
                    object: MigrationObject,
                    primary: String,
                    orderKey: MessageHistoryOrderKey,
                    owner: String,
                    jid: String,
                    conversationType: ClientSynchronizationManager.ConversationType
                )]] = [:]
                migration.enumerateObjects(ofType: MessageStorageItem.className()) { oldObject, newObject in
                    guard let newObject else { return }
                    let primary = oldObject?["primary"] as? String ?? ""
                    let owner = oldObject?["owner"] as? String ?? ""
                    let jid = oldObject?["opponent"] as? String ?? ""
                    let conversationType = ClientSynchronizationManager.ConversationType(
                        rawValue: oldObject?["conversationType_"] as? String
                            ?? ClientSynchronizationManager.ConversationType.regular.rawValue
                    ) ?? .regular
                    let components = MessageHistoryPositionComponents.make(
                        primary: primary,
                        archivedId: oldObject?["archivedId"] as? String,
                        messageId: oldObject?["messageId"] as? String,
                        date: oldObject?["date"] as? Date ?? Date(timeIntervalSince1970: 0)
                    )
                    newObject["historyPositionOrdinal"] = components.ordinal
                    newObject["historyPositionKind"] = components.kind
                    newObject["historyPositionHigh"] = components.high
                    newObject["historyPositionLow"] = components.low
                    newObject["historyPositionDiscriminator"] = components.discriminator
                    newObject["historyPreviousMessagePrimary"] = nil
                    newObject["historyNextMessagePrimary"] = nil
                    newObject["historyLinkedIndexVersion"] = 0

                    let isDeleted = oldObject?["isDeleted"] as? Bool ?? false
                    guard !isDeleted, primary.isNotEmpty, owner.isNotEmpty, jid.isNotEmpty else { return }
                    let conversationPrimary = ChatLocalHistoryIndexStorageItem.genPrimary(
                        owner: owner,
                        jid: jid,
                        conversationType: conversationType
                    )
                    rowsByConversation[conversationPrimary, default: []].append((
                        object: newObject,
                        primary: primary,
                        orderKey: MessageHistoryOrderKey(
                            primary: primary,
                            archivedId: oldObject?["archivedId"] as? String,
                            messageId: oldObject?["messageId"] as? String,
                            date: oldObject?["date"] as? Date ?? Date(timeIntervalSince1970: 0)
                        ),
                        owner: owner,
                        jid: jid,
                        conversationType: conversationType
                    ))
                }

                for (conversationPrimary, unsortedRows) in rowsByConversation {
                    let rows = unsortedRows.sorted { $0.orderKey < $1.orderKey }
                    for (index, row) in rows.enumerated() {
                        row.object["historyPreviousMessagePrimary"] = index > 0 ? rows[index - 1].primary : nil
                        row.object["historyNextMessagePrimary"] = index + 1 < rows.count ? rows[index + 1].primary : nil
                        row.object["historyLinkedIndexVersion"] = ChatLocalHistoryIndexStorageItem.currentVersion
                    }
                    guard let first = rows.first, let last = rows.last else { continue }
                    migration.create(
                        ChatLocalHistoryIndexStorageItem.className(),
                        value: [
                            "primary": conversationPrimary,
                            "owner": first.owner,
                            "jid": first.jid,
                            "conversationType_": first.conversationType.rawValue,
                            "oldestMessagePrimary": first.primary,
                            "newestMessagePrimary": last.primary,
                            "indexedVisibleCount": rows.count,
                            "version": ChatLocalHistoryIndexStorageItem.currentVersion
                        ]
                    )
                }
            }
            if oldSchemaVersion < 13 {
                migration.enumerateObjects(ofType: NotificationStorageItem.className()) { oldObject, newObject in
                    guard let newObject else { return }
                    let existingAssociatedJid = oldObject?["associatedJid"] as? String
                    guard existingAssociatedJid?.isNotEmpty != true else { return }

                    var sourceChatJid: String?
                    if let metadata = oldObject?["metadata_"] as? String,
                       let data = metadata.data(using: .utf8),
                       let dictionary = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        sourceChatJid = dictionary["sourceChatJid"] as? String
                    }
                    let originalSenderJid = oldObject?["originalSenderJid"] as? String
                    let conversationJid = sourceChatJid?.isNotEmpty == true
                        ? sourceChatJid
                        : (originalSenderJid?.isNotEmpty == true ? originalSenderJid : nil)
                    newObject["associatedJid"] = conversationJid
                }
            }
            if oldSchemaVersion < 14 {
                // The canonical group tables are intentionally created empty.
                // There is no conversion from the legacy group schema.
            }
            if oldSchemaVersion < 18 {
                // Existing messages have no durable @all send intent. The new
                // fields keep their nil/false defaults; only newly composed
                // messages can be retried with an empty canonical <mentions/>.
            }
            if oldSchemaVersion < 19 {
                struct LegacyChatBoundary {
                    let snapshotArchiveID: String?
                    let lastMessageID: String?
                    let unreadAfterID: String?
                    let unreadCount: Int
                }

                var chatBoundaries: [String: LegacyChatBoundary] = [:]
                migration.enumerateObjects(ofType: LastChatsStorageItem.className()) { oldObject, _ in
                    guard let primary = oldObject?["primary"] as? String,
                          primary.isNotEmpty else {
                        return
                    }
                    chatBoundaries[primary] = LegacyChatBoundary(
                        snapshotArchiveID: oldObject?["syncSnapshotLastArchiveId"] as? String,
                        lastMessageID: oldObject?["lastMessageId"] as? String,
                        unreadAfterID: oldObject?["syncUnreadAfterId"] as? String,
                        unreadCount: oldObject?["syncUnreadCount"] as? Int ?? 0
                    )
                }

                migration.enumerateObjects(
                    ofType: RegularChatArchiveSyncStateStorageItem.className()
                ) { oldObject, _ in
                    guard let primary = oldObject?["primary"] as? String,
                          let owner = oldObject?["owner"] as? String,
                          let jid = oldObject?["jid"] as? String,
                          primary.isNotEmpty,
                          owner.isNotEmpty,
                          jid.isNotEmpty else {
                        return
                    }
                    let conversationTypeRaw = oldObject?["conversationType_"] as? String
                        ?? ClientSynchronizationManager.ConversationType.regular.rawValue
                    let chatBoundary = chatBoundaries[primary]
                    let fingerprint = ArchiveSyncFingerprint(
                        completedSnapshotStamp: ClientSynchronizationManager.completedSnapshotStamp(
                            for: owner
                        ),
                        lastArchiveID: oldObject?["lastSnapshotArchiveId"] as? String
                            ?? chatBoundary?.snapshotArchiveID,
                        lastMessageID: oldObject?["lastSnapshotMessageId"] as? String
                            ?? chatBoundary?.lastMessageID,
                        unreadAfterID: chatBoundary?.unreadAfterID,
                        unreadCount: chatBoundary?.unreadCount ?? 0
                    ).stableValue
                    let segmentsJSON = ConversationArchiveCoverageStorageItem.provisionalSegmentsJSON(
                        legacyRangesJSON: oldObject?["loadedRangesJSON"] as? String ?? "[]",
                        reachesArchiveStart: oldObject?["olderArchiveEndReached"] as? Bool ?? false,
                        reachesLiveEdge: oldObject?["newerLiveEdgeReached"] as? Bool ?? false,
                        fingerprint: fingerprint
                    )
                    let now = Date()
                    migration.create(
                        ConversationArchiveCoverageStorageItem.className(),
                        value: [
                            "primary": primary,
                            "owner": owner,
                            "jid": jid,
                            "conversationType_": conversationTypeRaw,
                            "segmentsJSON": segmentsJSON,
                            "coverageGeneration": Int64(0),
                            "lastObservedXEPSYNCFingerprint": fingerprint,
                            "createdAt": now,
                            "updatedAt": now,
                        ]
                    )
                }
            }
            if oldSchemaVersion < 20 {
                // Do not backfill from `archivedId`: old rows overload that
                // field with protocol stanza IDs, so doing so would fabricate
                // unverified MAM cursor evidence. A subsequent MAM replay
                // reconciles the outer result ID safely.
                migration.enumerateObjects(
                    ofType: MessageStorageItem.className()
                ) { _, newObject in
                    newObject?["mamArchiveId"] = ""
                }

                // Schema-19 coverage was built from the legacy archive-ID
                // projection. Once schema 20 removes that projection as a
                // source of MAM/RSM identity, any persisted verified proof
                // (including an authoritative-empty proof) must be made
                // ineligible for admission until a new MAM replay proves it.
                // Keep the message and chat rows themselves intact.
                var staleCoveragePrimaryIDs = Set<String>()
                migration.enumerateObjects(
                    ofType: ConversationArchiveCoverageStorageItem.className()
                ) { oldObject, newObject in
                    let primary = (
                        oldObject?["primary"] as? String
                        ?? newObject?["primary"] as? String
                        ?? ""
                    ).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard primary.isNotEmpty else { return }

                    let coverageGeneration = (
                        oldObject?["coverageGeneration"] as? NSNumber
                    )?.int64Value ?? 0
                    let fingerprint = (
                        oldObject?["lastObservedXEPSYNCFingerprint"] as? String
                        ?? newObject?["lastObservedXEPSYNCFingerprint"] as? String
                        ?? ""
                    ).trimmingCharacters(in: .whitespacesAndNewlines)
                    let segmentsJSON = (
                        oldObject?["segmentsJSON"] as? String
                        ?? newObject?["segmentsJSON"] as? String
                        ?? "[]"
                    )
                    let containsVerifiedSegment = segmentsJSON.data(using: .utf8)
                        .flatMap { try? JSONDecoder().decode([ArchiveCoverageSegment].self, from: $0) }
                        .map { segments in segments.contains(where: { $0.isVerified }) } ?? false
                    let hasSessionProof = fingerprint.hasPrefix("session:")
                    guard coverageGeneration > 0 || hasSessionProof || containsVerifiedSegment else {
                        return
                    }

                    staleCoveragePrimaryIDs.insert(primary)
                    newObject?["segmentsJSON"] = "[]"
                    newObject?["coverageGeneration"] = Int64(0)
                    newObject?["lastObservedXEPSYNCFingerprint"] = nil
                    newObject?["updatedAt"] = Date()
                }

                if staleCoveragePrimaryIDs.isNotEmpty {
                    migration.enumerateObjects(
                        ofType: RegularChatArchiveSyncStateStorageItem.className()
                    ) { oldObject, newObject in
                        let primary = (
                            oldObject?["primary"] as? String
                            ?? newObject?["primary"] as? String
                            ?? ""
                        ).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard staleCoveragePrimaryIDs.contains(primary) else { return }

                        newObject?["oldestLoadedArchiveId"] = nil
                        newObject?["newestLoadedArchiveId"] = nil
                        newObject?["loadedRangesJSON"] = "[]"
                        newObject?["knownGapsJSON"] = "[]"
                        newObject?["olderArchiveEndReached"] = false
                        newObject?["newerLiveEdgeReached"] = false
                        newObject?["updatedAt"] = Date()
                    }

                    migration.enumerateObjects(
                        ofType: LastChatsStorageItem.className()
                    ) { oldObject, newObject in
                        let primary = (
                            oldObject?["primary"] as? String
                            ?? newObject?["primary"] as? String
                            ?? ""
                        ).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard staleCoveragePrimaryIDs.contains(primary) else { return }

                        newObject?["isSynced"] = false
                        newObject?["isInitialArchiveLoaded"] = false
                        newObject?["fullArchiveLoaded"] = false
                        newObject?["lastLoadedMessageHistoryId"] = nil
                    }
                }
            }
            if oldSchemaVersion < 21 {
                // XEP-SYNC `unread@after` is a raw protocol stanza ID, not a
                // MAM cursor. Keep an indexed numeric projection so the local
                // lookup is both valid in Realm and independent of MAM order.
                migration.enumerateObjects(
                    ofType: MessageStorageItem.className()
                ) { oldObject, newObject in
                    let archivedID = (
                        oldObject?["archivedId"] as? String
                        ?? newObject?["archivedId"] as? String
                    )
                    newObject?["rawProtocolStanzaIDNumericValue"] =
                        MessageStorageItem.rawProtocolStanzaIDNumericValue(
                            from: archivedID
                        )
                }
            }
            if oldSchemaVersion < 23,
               migration.newSchema.objectSchema.contains(where: { $0.className == SignalDeviceStorageItem.className() }) {
                // Historical trusted rows cannot prove current PEP membership.
                migration.enumerateObjects(ofType: SignalDeviceStorageItem.className()) { _, newObject in
                    newObject?["isInDeviceList"] = false
                }
            }
            if oldSchemaVersion < 24,
               migration.newSchema.objectSchema.contains(where: { $0.className == MessageStanzaStorageItem.className() }) {
                // Legacy XML and success markers are not proof of a verified
                // receive. Keep history untouched and start with no evidence.
                migration.enumerateObjects(ofType: MessageStanzaStorageItem.className()) { _, newObject in
                    newObject?["omemo2ReplayFingerprint"] = nil
                }
            }
            if oldSchemaVersion < 30,
               let newMessageSchema = migration.newSchema.objectSchema.first(where: { $0.className == MessageStorageItem.className() }) {
                let oldProperties = Set(migration.oldSchema.objectSchema
                    .first(where: { $0.className == MessageStorageItem.className() })?
                    .properties.map(\.name) ?? [])
                let newProperties = Set(newMessageSchema.properties.map(\.name))
                migration.enumerateObjects(ofType: MessageStorageItem.className()) { _, row in
                    guard let row else { return }
                    if newProperties.contains("normalDisplayedStanzaID") && !oldProperties.contains("normalDisplayedStanzaID") {
                        row["normalDisplayedStanzaID"] = ""
                    }
                    if newProperties.contains("displayedMarkerAcked") && !oldProperties.contains("displayedMarkerAcked") {
                        row["displayedMarkerAcked"] = false
                    }
                    for field in ["normalDisplayedAttemptBinding", "deferredDisplayedAttemptBinding",
                                  "displayedMarkerAcknowledgedBinding"]
                    where newProperties.contains(field) && !oldProperties.contains(field) {
                        row[field] = ""
                    }
                }
            }
            if oldSchemaVersion < 29,
               let newMessageSchema = migration.newSchema.objectSchema.first(where: { $0.className == MessageStorageItem.className() }) {
                let oldProperties = Set(migration.oldSchema.objectSchema
                    .first(where: { $0.className == MessageStorageItem.className() })?
                    .properties.map(\.name) ?? [])
                let newProperties = Set(newMessageSchema.properties.map(\.name))
                migration.enumerateObjects(ofType: MessageStorageItem.className()) { old, row in
                    guard let row else { return }
                    if oldSchemaVersion < 28 || !oldProperties.contains("pendingDeferredDisplayed") {
                        // Existing rows never acquire an inferred display intent.
                        row["pendingDeferredDisplayed"] = false
                    }
                    if oldSchemaVersion < 28 || !oldProperties.contains("deferredDisplayedStanzaID") {
                        row["deferredDisplayedStanzaID"] = ""
                    }
                    if oldSchemaVersion < 28 || !oldProperties.contains("deferredDisplayedAttemptGeneration") {
                        row["deferredDisplayedAttemptGeneration"] = ""
                    }
                    // Intermediate schema 28 could persist the intent before
                    // the marker stanza-ID field existed. Preserve it and
                    // give it a durable unique ID without inventing an attempt.
                    let hasPending = oldSchemaVersion >= 28 && oldProperties.contains("pendingDeferredDisplayed") &&
                        (old?["pendingDeferredDisplayed"] as? Bool == true)
                    if hasPending && (row["deferredDisplayedStanzaID"] as? String ?? "").isEmpty {
                        row["deferredDisplayedStanzaID"] = "deferred-displayed-\(UUID().uuidString)"
                        row["deferredDisplayedAttemptGeneration"] = ""
                    }
                    if newProperties.contains("liveUnreadIngressKind_") && !oldProperties.contains("liveUnreadIngressKind_") {
                        row["liveUnreadIngressKind_"] = ""
                    }
                    if newProperties.contains("liveUnreadMembershipUnknown") && !oldProperties.contains("liveUnreadMembershipUnknown") {
                        row["liveUnreadMembershipUnknown"] = false
                    }
                }
            }
            if oldSchemaVersion < 27,
               migration.newSchema.objectSchema.contains(where: { $0.className == MessageStorageItem.className() }) {
                migration.enumerateObjects(ofType: MessageStorageItem.className()) { _, row in
                    guard let row else { return }
                    let components = MessageHistoryPositionComponents.make(
                        primary: row["primary"] as? String ?? "",
                        archivedId: nil,
                        messageId: row["messageId"] as? String,
                        date: row["date"] as? Date ?? Date(timeIntervalSince1970: 0)
                    )
                    row["historyPositionOrdinal"] = components.ordinal
                    row["historyPositionKind"] = components.kind
                    row["historyPositionHigh"] = components.high
                    row["historyPositionLow"] = components.low
                    row["historyPositionDiscriminator"] = components.discriminator
                    row["rawProtocolStanzaIDNumericValue"] = Int64(0)
                    row["historyLinkedIndexVersion"] = 0
                    row["historyPreviousMessagePrimary"] = nil
                    row["historyNextMessagePrimary"] = nil
                }
                if migration.newSchema.objectSchema.contains(where: { $0.className == ChatLocalHistoryIndexStorageItem.className() }) {
                    // Remove derived metadata as well as row links. Otherwise
                    // the next upsert could promote a stale state to current
                    // without rebuilding the rest of the conversation.
                    migration.deleteData(forType: ChatLocalHistoryIndexStorageItem.className())
                }
            }
            if oldSchemaVersion < 26,
               migration.newSchema.objectSchema.contains(where: { $0.className == SignalIdentityStorageItem.className() }) {
                migration.enumerateObjects(ofType: SignalIdentityStorageItem.className()) { _, newObject in
                    newObject?["cryptoBackend"] = ""
                }
            }
            if oldSchemaVersion < 22 {
                // Existing bytes remain legacy Signal records. The OMEMO2
                // ratchets and pre-key consumption live in a separate atomic
                // protected account item; no root/chain keys are converted.
                if migration.newSchema.objectSchema.contains(where: { $0.className == SessionRecordStorageItem.className() }) {
                    migration.enumerateObjects(ofType: SessionRecordStorageItem.className()) { _, newObject in
                        newObject?["profile_"] = SessionRecordStorageItem.legacyProfile
                    }
                }
                if migration.newSchema.objectSchema.contains(where: { $0.className == SignalIdentityStorageItem.className() }) {
                    migration.enumerateObjects(ofType: SignalIdentityStorageItem.className()) { _, newObject in
                        newObject?["protocolProfile"] = SessionRecordStorageItem.legacyProfile
                    }
                }
            }
        },
        deleteRealmIfMigrationNeeded: false) { total, used in
            let limit = 100 * 1024 * 1024
            return total > limit && Double(used) / Double(total) < 0/5
        }
}

func realmMigrations(
    scheme: UInt64,
    inMemoryIdentifier: String? = nil
) {
    let config = makeRealmMigrationConfiguration(
        scheme: scheme,
        inMemoryIdentifier: inMemoryIdentifier
    )

//    if _DEBUG {
//        print(config.fileURL)
//    }
    Realm.Configuration.defaultConfiguration = config
}
