import XCTest
@testable import xabber

final class MentionSearchRankingTests: XCTestCase {
    private func snapshot(_ members: [GroupMember], privacy: GroupPrivacy = .publicGroup) -> ComposerMentionSnapshot {
        ComposerMentionSnapshot(owner: "owner@test.org", groupJID: "stage@test.org", selfMemberID: "me",
                                senderRole: .member, members: members, privacy: privacy)
    }

    func testWebSpellingsAndLooseMatchesOnlyAtWordStarts() {
        let cases = [
            ("Аня", "anya", true), ("Игорь", "igor", true), ("Galina", "галина", true),
            ("José", "jose", true), ("José", "osé", true), ("Кирилл", "kirill", true),
            ("Мария Юлия", "yulia", true), ("Андрей", "Andrey", true), ("Александр", "Alexander", true),
            ("Williams", "Илья", false), ("Andy", "and", true), ("Boris", "brs", false),
            ("Artem", "artym", true), ("Артём", "артем", true), ("Ksenia", "xenia", true)
        ]
        for (name, query, expected) in cases {
            let group = snapshot([GroupMember(id: "1", jid: "zz@test.org", nickname: name)])
            XCTAssertEqual(!group.memberCandidates(for: query).isEmpty, expected, "\(query) → \(name)")
        }
    }

    func testLiteralThenSubstringThenTransliterationThenOutlineAndStableTies() {
        let group = snapshot([
            GroupMember(id: "z", nickname: "Alexander"),
            GroupMember(id: "b", nickname: "Александр"),
            GroupMember(id: "x", nickname: "Ben Alexander"),
            GroupMember(id: "a", nickname: "Alexander"),
            GroupMember(id: "w", nickname: "Александер")
        ])
        XCTAssertEqual(group.memberCandidates(for: "alexander").map(\.memberId), ["a", "z", "x", "w", "b"])
    }

    func testSearchUsesAllowedLoginAndJIDButNeverIndexesIncognitoAddresses() {
        let member = GroupMember(id: "alias", jid: "igor.boldin@redsolution.com", nickname: "Участник")
        for query in ["igor.boldin", "igor.boldin@redsolution.com", "redsolution", "игорь"] {
            XCTAssertEqual(snapshot([member]).memberCandidates(for: query).map(\.memberId), ["alias"])
            XCTAssertTrue(snapshot([member], privacy: .incognito).memberCandidates(for: query).isEmpty)
        }
    }

    func testIncognitoDoesNotUseAnAddressSuppliedAsAFallbackNickname() throws {
        let group = snapshot([GroupMember(id: "public-id", jid: "secret@private.test/ios",
            nickname: " SECRET@private.test ")], privacy: .incognito)
        let candidate = try XCTUnwrap(group.memberCandidates(for: "").first)
        XCTAssertEqual(candidate.nickname, "public-id")
        XCTAssertTrue(group.memberCandidates(for: "secret").isEmpty)
        XCTAssertTrue(group.memberCandidates(for: "private.test").isEmpty)
        XCTAssertNil(candidate.mentionEntity.jid)
        let hidden = snapshot([GroupMember(id: "b", nickname: "User <address@hidden.test>")], privacy: .incognito)
        XCTAssertTrue(hidden.memberCandidates(for: "hidden").isEmpty)
        XCTAssertEqual(hidden.candidate(memberID: "b")?.nickname, "b")
    }

    func testLimitAppliesAfterSearchingTheEntireRoster() {
        let roster = snapshot((0..<65).map { GroupMember(id: "id\($0)", nickname: "User \($0)") })
        XCTAssertEqual(roster.memberCandidates(for: "").count, 50)
        XCTAssertEqual(roster.memberCandidates(for: "user").count, 50)
        XCTAssertEqual(roster.memberCandidates(for: "user 64").map(\.memberId), ["id64"])
        XCTAssertEqual(roster.candidate(memberID: "id64")?.nickname, "User 64")
    }

    @MainActor
    func testNewProjectionInvalidatesOldNamesAddressesAndDepartedMembers() throws {
        let chat = ChatViewController()
        chat.owner = "me@test.org"
        chat.jid = "room@test.org"
        chat.conversationType = .group
        func apply(_ others: [GroupMember], _ privacy: GroupPrivacy) {
            chat.canonicalGroupProjectionState = ChatGroupProjectionState(
                pinnedMessageIDs: nil, selfMemberID: "me",
                members: [GroupMember(id: "me", role: .admin)] + others, memberCount: others.count + 1,
                capabilities: .derive(role: .admin, permissionSet: nil), isActive: true, isDeleted: false,
                groupPrimary: GroupStorageKey.groupPrimary(owner: chat.owner, groupJID: chat.jid), privacy: privacy)
        }
        apply([GroupMember(id: "a", jid: "secret@test.org", nickname: "Аня")], .publicGroup)
        let old = try XCTUnwrap(chat.mentionSnapshot)
        XCTAssertEqual(old.memberCandidates(for: "secret").count, 1)
        apply([GroupMember(id: "a", jid: "secret@test.org", nickname: "Игорь")], .incognito)
        let updated = try XCTUnwrap(chat.mentionSnapshot)
        XCTAssertTrue(updated.memberCandidates(for: "secret").isEmpty)
        XCTAssertTrue(updated.memberCandidates(for: "anya").isEmpty)
        XCTAssertEqual(updated.memberCandidates(for: "igor").count, 1)
        apply([], .incognito)
        XCTAssertTrue(try XCTUnwrap(chat.mentionSnapshot).memberCandidates(for: "igor").isEmpty)
    }

    func testPreparedRosterSearchPerformance() {
        let roster = snapshot((0..<2000).map { GroupMember(id: "id\($0)", nickname: "Участник \($0)") })
        XCTAssertEqual(roster.memberCandidates(for: "uchastnik 1987").first?.memberId, "id1987")
        measure {
            _ = roster.memberCandidates(for: "уча")
            _ = roster.memberCandidates(for: "uchastnik 1987")
        }
    }
}
