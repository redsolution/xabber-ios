#!/usr/bin/env bash
# Keep source inspections on the checkout. The hosted suite runs on either iOS destination.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "$#" == 1 && "$1" == host ]]; then
    exec python3 -B -m unittest discover -s tools/tests -p 'test_mentions_source_contracts.py' -v
fi

if [[ "$#" != 2 || "$1" != runtime || ( "$2" != en_US && "$2" != ru_RU ) ]]; then
    echo "Usage: $0 host | XABBER_DESTINATION=... $0 runtime en_US|ru_RU" >&2
    exit 2
fi
: "${XABBER_DESTINATION:?Set a concrete iOS or iOS Simulator destination}"

# A generated .xctestrun retains its build language. Regenerate it when switching locales.
export TEST_RUNNER_XABBER_DISABLE_ACCOUNT_AUTOCONNECT=1
export TEST_RUNNER_XABBER_ISOLATED_STORAGE=1
export TEST_RUNNER_XABBER_TEST_EXPECTED_LANGUAGE="${2%%_*}"
export TEST_RUNNER_XABBER_TEST_EXPECTED_LOCALE="$2"

tests=(
    ChatListUnreadMentionBadgeTests
    GroupChatCanonicalMembersUITests
    GroupLegacyXMLHardCutTests
    GroupRepositoryProjectionTests
    MentionReadAndPagingTests/testTotalCountAndJumpWindowRemainIndependentAcrossPageBoundaries
    MentionReadAndPagingTests/testObservingCountBeyondPageWhenLastChatHintAndFirstPageDoNotChange
    MentionSearchRankingTests/testNewProjectionInvalidatesOldNamesAddressesAndDepartedMembers
    ChatFileAttachmentPipelineTests
    ClientSynchronizationPaginationTests/testArchiveReplayReconcilesSyncMessageWithoutDuplicate
    ClientSynchronizationPaginationTests/testGroupPreviewForeignSystemMarkupCannotHideAuthorMentionOrAttachment
    ClientSynchronizationPaginationTests/testGroupPreviewMatchesMaterializedMessageAcrossSnapshotAndReplay
    ClientSynchronizationPaginationTests/testGroupPreviewMatchesMessageMaterializedFromMAMPage
    ClientSynchronizationPaginationTests/testGroupPreviewPreservesInvitationsAndIndependentSystemFormats
    ClientSynchronizationPaginationTests/testGroupPreviewRecognizesOnlyCanonicalArchivedEvents
    ClientSynchronizationPaginationTests/testInitialSnapshotPersistsLastMessageForEveryConversationType
    ClientSynchronizationPaginationTests/testListOnlyGroupPreviewProjectsAuthorWithoutTimelineRosterOrHydrationWrites
    ClientSynchronizationPaginationTests/testListOnlyPreviewParserUsesSafeAttachmentAndSystemFallbacks
    ClientSynchronizationPaginationTests/testRepeatedGroupSyncRepairsEpochDateForSameLastMessage
    ClientSynchronizationPaginationTests/testSyncLastMessagesSurviveSnapshotPaginationWithoutArchiveCoverage
    GroupStanzaRouterTests/testCreateSystemEventIsRejectedLiveAndAcceptedOnlyFromMAM
    GroupStanzaRouterTests/testMAMEnvelopeRoutesInnerCanonicalGroupMessage
    NotificationsSettingsViewControllerTests
)
exec tools/xcodebuild_cached.sh test -parallel-testing-enabled NO \
    -testLanguage "${2%%_*}" -testRegion "${2##*_}" \
    "${tests[@]/#/-only-testing:xabberTests/}"
