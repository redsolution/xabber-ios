import XCTest
import XMPPFramework
@testable import xabber

final class BotCommandsParserTests: XCTestCase {
    private var documents: [DDXMLDocument] = []
    func testParsesOrderedCommandsAndLocalizedMetadata() throws {
        let xml = try element("""
        <commands xmlns='https://xabber.com/protocol/bot-commands'>
          <command node='Погода' category='info'>
            <name>Weather</name><name xml:lang='ru'>Погода</name>
            <description xml:lang='ru'>Прогноз</description><usage>/Погода city</usage>
          </command>
          <command node='play' kind='webapp'><name xml:lang='fr'>Jouer</name></command>
          <command node='future' kind='unknown'><name>Future</name></command>
        </commands>
        """)
        let commands = try XCTUnwrap(BotCommandsParser.parse(xml))
        XCTAssertEqual(commands.map(\.node), ["Погода", "play", "future"])
        XCTAssertEqual(commands[0].kind, "command")
        XCTAssertEqual(commands[0].category, "info")
        XCTAssertEqual(commands[0].localizedName(languageTag: "ru-RU"), "Погода")
        XCTAssertEqual(commands[0].localizedDescription(languageTag: "ru-RU"), "Прогноз")
        XCTAssertEqual(commands[0].localizedUsage(languageTag: "ru"), "/Погода city")
        XCTAssertEqual(commands[1].localizedName(languageTag: "en"), "play")
        XCTAssertEqual(commands[1].kind, "webapp")
        XCTAssertFalse(commands[2].isExecutable)
    }

    func testRejectsMalformedSnapshotsRatherThanReturningEmptyList() throws {
        let invalid = [
            "<commands xmlns='wrong'/>",
            "<commands xmlns='https://xabber.com/protocol/bot-commands'><command node='a'/></commands>",
            "<commands xmlns='https://xabber.com/protocol/bot-commands'><command node='a'><name> </name></command></commands>",
            "<commands xmlns='https://xabber.com/protocol/bot-commands'><command node='a b'><name>A</name></command></commands>",
            "<commands xmlns='https://xabber.com/protocol/bot-commands'><command node='/a'><name>A</name></command></commands>",
            "<commands xmlns='https://xabber.com/protocol/bot-commands'><command node='a'><name>A</name></command><command node='a'><name>B</name></command></commands>",
            "<commands xmlns='https://xabber.com/protocol/bot-commands'><command node='a'><name xmlns='wrong'>A</name></command></commands>"
        ]
        for xml in invalid {
            XCTAssertNil(BotCommandsParser.parse(try element(xml)), xml)
        }
        XCTAssertEqual(BotCommandsParser.parse(try element("<commands xmlns='https://xabber.com/protocol/bot-commands'/>")), [])
    }

    func testLocalizedFieldsChooseExactThenLanguageThenDefault() throws {
        let xml = try element("""
        <commands xmlns='https://xabber.com/protocol/bot-commands'>
          <command node='test'><name>Default</name><name xml:lang='zh'>中文</name>
          <name xml:lang='zh-Hans'>简体</name><name xml:lang='zh-Hans-CN'>中国</name></command>
        </commands>
        """)
        let command = try XCTUnwrap(BotCommandsParser.parse(xml)?.first)
        XCTAssertEqual(command.localizedName(languageTag: "zh-Hans-CN"), "中国")
        XCTAssertEqual(command.localizedName(languageTag: "zh-Hans-SG"), "简体")
        XCTAssertEqual(command.localizedName(languageTag: "zh-TW"), "中文")
        XCTAssertEqual(command.localizedName(languageTag: "en-US"), "Default")
    }

    func testAcceptsPrefixedNamespaceAndIgnoresUnrelatedNestedElements() throws {
        let xml = try element("""
        <b:commands xmlns:b='https://xabber.com/protocol/bot-commands' xmlns:x='urn:other'>
          <x:extension><b:command node='nested'><b:name>Nested</b:name></b:command></x:extension>
          <b:command node='help'><b:name xml:lang='en'>Help</b:name><x:description>Other</x:description></b:command>
        </b:commands>
        """)
        let commands = try XCTUnwrap(BotCommandsParser.parse(xml))
        XCTAssertEqual(commands.map(\.node), ["help"])
        XCTAssertEqual(commands[0].localizedName(languageTag: "en-US"), "Help")
        XCTAssertNil(commands[0].localizedDescription(languageTag: "en"))
    }

    private func element(_ xml: String) throws -> DDXMLElement {
        let document = try DDXMLDocument(xmlString: xml, options: 0)
        documents.append(document)
        return try XCTUnwrap(document.rootElement())
    }
}

final class BotCommandsProjectionTests: XCTestCase {
    private var documents: [DDXMLDocument] = []

    func testMiniAppTitleUsesTrustedMatchingWebAppAndLocale() throws {
        let xml = try element("""
        <commands xmlns='https://xabber.com/protocol/bot-commands'>
          <command node='dashboard' kind='webapp'><name>Dashboard</name><name xml:lang='ru'>Кабинет</name></command>
          <command node='game' kind='webapp'><name>Game</name></command>
          <command node='help'><name>Help</name></command>
        </commands>
        """)
        let data = try JSONEncoder().encode(try XCTUnwrap(BotCommandsParser.parse(xml)))
        let snapshot = BotCatalogSnapshot(isBot: true, itemID: "current", data: data, accessDenied: false)

        XCTAssertEqual(BotMiniAppCommandSelection.localizedName(in: snapshot, appID: "dashboard", languageTag: "ru_RU"), "Кабинет")
        XCTAssertEqual(BotMiniAppCommandSelection.localizedName(in: snapshot, appID: "game", languageTag: "en"), "Game")
        XCTAssertNil(BotMiniAppCommandSelection.localizedName(in: snapshot, appID: "help", languageTag: "en"))
        XCTAssertNil(BotMiniAppCommandSelection.localizedName(in: snapshot, appID: "unknown", languageTag: "en"))
        XCTAssertNil(BotMiniAppCommandSelection.localizedName(in: snapshot, appID: nil, languageTag: "en"))
    }

    func testMiniAppTitleRejectsUnavailableOrUntrustedCatalogs() throws {
        let xml = try element("<commands xmlns='https://xabber.com/protocol/bot-commands'><command node='app' kind='webapp'><name>App</name></command></commands>")
        let data = try JSONEncoder().encode(try XCTUnwrap(BotCommandsParser.parse(xml)))
        let denied = BotCatalogSnapshot(isBot: true, itemID: "current", data: data, accessDenied: true)
        let nonBot = BotCatalogSnapshot(isBot: false, itemID: "current", data: data, accessDenied: false)
        let malformed = BotCatalogSnapshot(isBot: true, itemID: "current", data: Data("broken".utf8), accessDenied: false)
        let available = BotCatalogSnapshot(isBot: true, itemID: "current", data: data, accessDenied: false)

        for snapshot in [nil, denied, nonBot, malformed] {
            XCTAssertNil(BotMiniAppCommandSelection.localizedName(in: snapshot, appID: "app", languageTag: "en"))
        }
        for invalid in ["", "/app", "bad node", "bad\nnode", String(repeating: "x", count: 257)] {
            XCTAssertNil(BotMiniAppCommandSelection.localizedName(in: available, appID: invalid, languageTag: "en"))
        }
        let commands = try XCTUnwrap(BotCommandsParser.parse(xml))
        let duplicate = BotCatalogSnapshot(isBot: true, itemID: "current",
                                           data: try JSONEncoder().encode(commands + commands), accessDenied: false)
        XCTAssertNil(BotMiniAppCommandSelection.localizedName(in: duplicate, appID: "app", languageTag: "en"))
    }

    func testComposerMiniAppUsesFirstPublishedWebAppAndRejectsUnavailableCatalogs() throws {
        let xml = try element("""
        <commands xmlns='https://xabber.com/protocol/bot-commands'>
          <command node='help'><name>Help</name></command>
          <command node='dashboard' kind='webapp'><name>Dashboard</name></command>
          <command node='other' kind='webapp'><name>Other</name></command>
        </commands>
        """)
        let data = try JSONEncoder().encode(try XCTUnwrap(BotCommandsParser.parse(xml)))
        let valid = BotCatalogSnapshot(isBot: true, itemID: "published", data: data, accessDenied: false)
        XCTAssertEqual(BotCommandsProjection.firstWebAppNode(snapshot: valid), "dashboard")
        XCTAssertNil(BotCommandsProjection.firstWebAppNode(snapshot: nil))
        XCTAssertNil(BotCommandsProjection.firstWebAppNode(snapshot: BotCatalogSnapshot(isBot: false, itemID: nil, data: data, accessDenied: false)))
        XCTAssertNil(BotCommandsProjection.firstWebAppNode(snapshot: BotCatalogSnapshot(isBot: true, itemID: nil, data: data, accessDenied: true)))
        XCTAssertNil(BotCommandsProjection.firstWebAppNode(snapshot: BotCatalogSnapshot(isBot: true, itemID: nil, data: Data("bad".utf8), accessDenied: false)))
        let helpOnly = try element("<commands xmlns='https://xabber.com/protocol/bot-commands'><command node='help'><name>Help</name></command></commands>")
        let helpData = try JSONEncoder().encode(try XCTUnwrap(BotCommandsParser.parse(helpOnly)))
        XCTAssertNil(BotCommandsProjection.firstWebAppNode(snapshot: BotCatalogSnapshot(isBot: true, itemID: nil, data: helpData, accessDenied: false)))
        for invalid in ["", "/broken", "bad node", "bad\nnode", String(repeating: "x", count: 257)] {
            let command = BotCommand(node: invalid, kind: "webapp", category: nil,
                                     names: [.init(languageTag: nil, value: "Bad")], descriptions: [], usages: [], icon: nil)
            let bad = BotCatalogSnapshot(isBot: true, itemID: nil, data: try JSONEncoder().encode([command]), accessDenied: false)
            XCTAssertNil(BotCommandsProjection.firstWebAppNode(snapshot: bad), invalid)
        }
    }

    func testLaunchDetectionUsesCurrentCatalogAndActualOutgoingText() throws {
        let xml = try element("""
        <commands xmlns='https://xabber.com/protocol/bot-commands'>
          <command node='game' kind='webapp'><name>Game</name></command>
          <command node='help'><name>Help</name></command>
        </commands>
        """)
        let data = try JSONEncoder().encode(try XCTUnwrap(BotCommandsParser.parse(xml)))
        let available = BotCatalogSnapshot(isBot: true, itemID: "current", data: data, accessDenied: false)
        let denied = BotCatalogSnapshot(isBot: true, itemID: "current", data: data, accessDenied: true)
        XCTAssertEqual(BotCommandsProjection.webAppNode(snapshot: available, text: "/game hello"), "game")
        XCTAssertEqual(BotCommandsProjection.webAppNode(snapshot: available, text: "/game"), "game")
        XCTAssertNil(BotCommandsProjection.webAppNode(snapshot: available, text: "/help"))
        XCTAssertNil(BotCommandsProjection.webAppNode(snapshot: available, text: "/game2"))
        XCTAssertNil(BotCommandsProjection.webAppNode(snapshot: available, text: "hello /game"))
        XCTAssertNil(BotCommandsProjection.webAppNode(snapshot: denied, text: "/game"))
        XCTAssertNil(BotCommandsProjection.webAppNode(snapshot: nil, text: "/game"))
    }
    func testProjectsLocalizedCommandsAndExcludesUnknownKinds() throws {
        let xml = try element("""
        <commands xmlns='https://xabber.com/protocol/bot-commands'>
          <command node='help'><name>Help</name><name xml:lang='ru'>Помощь</name></command>
          <command node='game' kind='webapp'><name>Game</name></command>
          <command node='future' kind='unsupported'><name>Future</name></command>
        </commands>
        """)
        let commands = try XCTUnwrap(BotCommandsParser.parse(xml))
        let snapshot = BotCatalogSnapshot(isBot: true, itemID: "current", data: try JSONEncoder().encode(commands), accessDenied: false)
        let items = BotCommandsProjection.suggestions(snapshot: snapshot, languageTag: "ru", eligible: true)
        XCTAssertEqual(items.map(\.node), ["help", "game"])
        XCTAssertEqual(items.first?.title, "Помощь")
    }

    func testIgnoresUnavailableDeniedAndIneligibleCatalogs() throws {
        let snapshot = BotCatalogSnapshot(isBot: true, itemID: "current", data: Data("broken".utf8), accessDenied: false)
        XCTAssertTrue(BotCommandsProjection.suggestions(snapshot: nil, languageTag: "en", eligible: true).isEmpty)
        XCTAssertTrue(BotCommandsProjection.suggestions(snapshot: snapshot, languageTag: "en", eligible: true).isEmpty)
        let xml = try element("<commands xmlns='https://xabber.com/protocol/bot-commands'><command node='help'><name>Help</name></command></commands>")
        let data = try JSONEncoder().encode(try XCTUnwrap(BotCommandsParser.parse(xml)))
        let denied = BotCatalogSnapshot(isBot: true, itemID: "current", data: data, accessDenied: true)
        let available = BotCatalogSnapshot(isBot: true, itemID: "current", data: data, accessDenied: false)
        XCTAssertTrue(BotCommandsProjection.suggestions(snapshot: denied, languageTag: "en", eligible: true).isEmpty)
        XCTAssertTrue(BotCommandsProjection.suggestions(snapshot: available, languageTag: "en", eligible: false).isEmpty)
    }

    private func element(_ xml: String) throws -> DDXMLElement {
        let document = try DDXMLDocument(xmlString: xml, options: 0)
        documents.append(document)
        return try XCTUnwrap(document.rootElement())
    }
}

@MainActor
final class BotMiniAppChatListCellTests: XCTestCase {
    func testMiniAppBadgeMatchesUnreadPositionAndUsesCurrentAccountColor() {
        let cell = ChatListTableViewCell(style: .default, reuseIdentifier: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 390, height: 84)
        func configure(color: UIColor, unread: Int) {
            cell.configure("bot@example.test", owner: "owner@example.test", username: "Bot", attributedUsername: nil,
                           message: "Hello", date: nil, deliveryState: nil, isMute: false, isSynced: true,
                           isGroupchat: false, status: .online, entity: .bot, conversationType: .regular,
                           unread: unread, unreadString: nil, indicator: .clear, isDraft: false, isAttachment: false,
                           groupchatNickname: nil, isSystem: false, subRequest: false, avatarUrl: nil,
                           hasErrorInChat: false, verAction: false)
            cell.setMiniAppAction(color: color) { }
            cell.layoutIfNeeded()
        }

        configure(color: .systemPurple, unread: 3)
        let miniFrame = cell.miniAppBadge.convert(cell.miniAppBadge.bounds, to: cell.contentView)
        let unreadFrame = cell.badgeView.convert(cell.badgeView.bounds, to: cell.contentView)
        XCTAssertEqual(miniFrame.height, unreadFrame.height, accuracy: 0.5)
        XCTAssertEqual(miniFrame.midY, unreadFrame.midY, accuracy: 0.5)
        XCTAssertEqual(cell.miniAppBadge.layer.cornerRadius, cell.badgeView.layer.cornerRadius)
        XCTAssertEqual(cell.miniAppBadge.backgroundColor, .systemPurple)
        XCTAssertFalse(miniFrame.intersects(unreadFrame))
        XCTAssertEqual(cell.miniAppLabel.text, L10n.text("common__action__open", fallback: "Open"))
        XCTAssertNil(cell.miniAppButton.image(for: .normal))

        configure(color: .systemOrange, unread: 0)
        XCTAssertTrue(cell.badgeView.isHidden)
        XCTAssertEqual(cell.miniAppBadge.backgroundColor, .systemOrange)
        cell.prepareForReuse()
        XCTAssertTrue(cell.miniAppButton.isHidden)
    }

    func testMiniAppButtonIsHiddenUntilAnActionIsProvidedAndHandlesItsOwnTap() {
        let cell = ChatListTableViewCell(style: .default, reuseIdentifier: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 320, height: 84)
        XCTAssertTrue(cell.miniAppButton.isHidden)

        var taps = 0
        cell.setMiniAppAction { taps += 1 }
        cell.layoutIfNeeded()
        XCTAssertFalse(cell.miniAppButton.isHidden)
        XCTAssertEqual(cell.miniAppButton.accessibilityIdentifier, "chat-list.bot-mini-app")
        XCTAssertGreaterThanOrEqual(cell.miniAppButton.bounds.width, 44)
        XCTAssertGreaterThanOrEqual(cell.miniAppButton.bounds.height, 44)
        cell.miniAppButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(taps, 1)

        cell.setMiniAppAction(nil)
        XCTAssertTrue(cell.miniAppButton.isHidden)
        cell.miniAppButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(taps, 1)
    }

    func testReuseClearsThePreviousMiniAppAction() {
        let cell = ChatListTableViewCell(style: .default, reuseIdentifier: nil)
        var taps = 0
        cell.setMiniAppAction { taps += 1 }
        cell.prepareForReuse()
        XCTAssertTrue(cell.miniAppButton.isHidden)
        cell.miniAppButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(taps, 0)
    }

    func testReplacingActionDispatchesOnlyToTheNewRow() {
        let cell = ChatListTableViewCell(style: .default, reuseIdentifier: nil)
        var opened: [String] = []
        cell.setMiniAppAction { opened.append("first@example.test") }
        cell.setMiniAppAction { opened.append("second@example.test") }

        cell.miniAppButton.sendActions(for: .touchUpInside)

        XCTAssertEqual(opened, ["second@example.test"])
    }
}

@MainActor
final class BotBadgeProjectionTests: XCTestCase {
    func testGroupConversationUsesGroupBadgeWithoutRosterResource() {
        for resource: RosterItemEntity? in [nil, .contact, .bot] {
            for isBot in [false, true] {
                XCTAssertEqual(BotBadgeProjection.entity(resource: resource, isBot: isBot, conversationType: .group), .groupchat)
            }
        }
        for entity: RosterItemEntity in [.groupchat, .privateChat, .incognitoChat, .issue, .server] {
            XCTAssertEqual(BotBadgeProjection.entity(resource: entity, isBot: false, conversationType: .group), entity)
        }
    }

    func testGroupConversationWithoutResourceShowsProminentOfflineGroupIcon() throws {
        let entity = BotBadgeProjection.entity(resource: nil, isBot: false, conversationType: .group)
        let cell = ChatListTableViewCell(style: .default, reuseIdentifier: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 390, height: 84)
        cell.configure("group@example.test", owner: "owner@example.test", username: "Group", attributedUsername: nil,
                       message: "Hello", date: nil, deliveryState: nil, isMute: false, isSynced: true,
                       isGroupchat: true, status: .offline, entity: entity, conversationType: .group,
                       unread: 0, unreadString: nil, indicator: .clear, isDraft: false, isAttachment: false,
                       groupchatNickname: nil, isSystem: false, subRequest: false, avatarUrl: nil,
                       hasErrorInChat: false, verAction: false)
        cell.layoutIfNeeded()

        XCTAssertEqual(cell.statusIndicator.frame.size, CGSize(width: 16, height: 16))
        let icon = try XCTUnwrap(cell.statusIndicator.subviews.compactMap { $0 as? UIImageView }.first)
        let expectedIcon = try XCTUnwrap(UIImage(named: "badge-circle-big-group-public"))
        XCTAssertFalse(icon.isHidden)
        XCTAssertEqual(icon.image?.pngData(), expectedIcon.pngData())
        XCTAssertNotEqual(cell.statusIndicator.color, .clear)
    }

    func testBotEvidenceOnlyOverridesRegularContact() {
        XCTAssertEqual(BotBadgeProjection.entity(resource: .contact, isBot: true, conversationType: .regular), .bot)
        XCTAssertEqual(BotBadgeProjection.entity(resource: nil, isBot: true, conversationType: .regular), .bot)
        XCTAssertEqual(BotBadgeProjection.entity(resource: .contact, isBot: false, conversationType: .regular), .contact)
        XCTAssertEqual(BotBadgeProjection.entity(resource: .groupchat, isBot: true, conversationType: .regular), .groupchat)
        XCTAssertEqual(BotBadgeProjection.entity(resource: .contact, isBot: true, conversationType: .omemo), .contact)
        XCTAssertEqual(BotBadgeProjection.entity(resource: .contact, isBot: true, conversationType: .saved), .contact)
    }

    func testOfflineBotBadgeHasVisibleColorAndReuseClearsIt() {
        let view = RoundedStatusView()
        view.setStatus(status: .offline, entity: .bot)
        XCTAssertNotEqual(view.color, .clear)
        view.setStatus(status: .offline, entity: .contact)
        XCTAssertEqual(view.color, .clear)
    }

    func testBotStatusUsesWebGlyphAndGroupStatusColors() throws {
        let view = RoundedStatusView(frame: CGRect(x: 0, y: 0, width: 16, height: 16))
        for status: ResourceStatus in [.online, .offline, .away] {
            view.setStatus(status: status, entity: .groupchat)
            let groupColor = view.color

            view.setStatus(status: status, entity: .bot)
            let icon = try XCTUnwrap(view.subviews.compactMap { $0 as? UIImageView }.first)
            let expected = try XCTUnwrap(UIImage(named: "bot.status.badge"))
            XCTAssertFalse(icon.isHidden)
            XCTAssertEqual(icon.image?.renderingMode, .alwaysTemplate)
            XCTAssertEqual(icon.image?.pngData(), expected.pngData())
            XCTAssertTrue(icon.tintColor.isEqual(UIColor.white))
            for style: UIUserInterfaceStyle in [.light, .dark] {
                let traits = UITraitCollection(userInterfaceStyle: style)
                let expectedColor = groupColor.resolvedColor(with: traits)
                XCTAssertEqual(icon.backgroundColor?.resolvedColor(with: traits), expectedColor)
                XCTAssertEqual(view.color.resolvedColor(with: traits), expectedColor)
            }
        }

        view.setStatus(status: .offline, entity: .contact)
        let icon = try XCTUnwrap(view.subviews.compactMap { $0 as? UIImageView }.first)
        XCTAssertTrue(icon.isHidden)
        XCTAssertNil(icon.image)
        XCTAssertEqual(view.color, .clear)
    }

    func testChatListBotBadgeMatchesGroupSizeAndResetsOnReuse() {
        let cell = ChatListTableViewCell(style: .default, reuseIdentifier: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 390, height: 84)
        func configure(_ entity: RosterItemEntity) {
            cell.configure("peer@example.test", owner: "owner@example.test", username: "Peer", attributedUsername: nil,
                           message: "Hello", date: nil, deliveryState: nil, isMute: false, isSynced: true,
                           isGroupchat: entity == .groupchat, status: .online, entity: entity,
                           conversationType: entity == .groupchat ? .group : .regular,
                           unread: 0, unreadString: nil, indicator: .clear, isDraft: false, isAttachment: false,
                           groupchatNickname: nil, isSystem: false, subRequest: false, avatarUrl: nil,
                           hasErrorInChat: false, verAction: false)
            cell.layoutIfNeeded()
        }
        configure(.groupchat)
        let groupFrame = cell.statusIndicator.frame
        XCTAssertEqual(groupFrame.size, CGSize(width: 16, height: 16))
        configure(.bot)
        XCTAssertEqual(cell.statusIndicator.frame, groupFrame)
        cell.prepareForReuse()
        configure(.contact)
        XCTAssertEqual(cell.statusIndicator.frame.size, CGSize(width: 12, height: 12))
    }
}
