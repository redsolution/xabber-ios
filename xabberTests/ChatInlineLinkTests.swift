import UIKit
import XCTest
@testable import xabber

@MainActor
final class ChatInlineLinkTests: XCTestCase {
    func testPickerIsNeutralAndMemberColorsMatchInComposerAuthorAndInlineLinkWithoutUsingHiddenJID() throws {
        let chat = groupChat()
        let member = GroupMember(id: "m", jid: "Alex@example.org/desktop", role: .member, nickname: "Alex")
        let input = ModernXabberInputView(frame: .zero)
        input.delegate = chat
        let target = ChatLinkTarget.members(chat.jid, member.id)
        for privacy in [GroupPrivacy.publicGroup, .incognito] {
            chat.canonicalGroupProjectionState = ChatGroupProjectionState(
                pinnedMessageIDs: nil, selfMemberID: "me", members: [
                    GroupMember(id: "me", role: .owner, nickname: "Me"), member
                ], memberCount: 2, capabilities: .derive(role: .owner, permissionSet: nil),
                isActive: true, isDeleted: false,
                groupPrimary: GroupStorageKey.groupPrimary(owner: chat.owner, groupJID: chat.jid), privacy: privacy
            )
            let candidate = try XCTUnwrap(chat.mentionSnapshot?.candidate(memberID: "m"))
            let key = try XCTUnwrap(candidate.memberColorKey)
            if privacy == .incognito {
                XCTAssertFalse(key.contains("alex"))
                XCTAssertNotEqual(key, GroupMentionAppearance.key(
                    groupJID: "other@example.org", memberID: "m", jid: member.jid, privacy: .incognito))
            } else {
                XCTAssertEqual(key, "alex@example.org")
            }
            let panelCell = ModernXabberInputView.MentionSuggestionsPanel.SuggestionCell(style: .default, reuseIdentifier: nil)
            panelCell.configure(with: candidate)
            let link = target.mentionColors(in: chat)
            let token = input.mentionComposerAttributes(for: candidate.mentionEntity)
            let author = chat.groupAuthorText(NSAttributedString(string: "Old name"), memberID: member.id)
            let fallback = chat.groupAuthorText(NSAttributedString(string: "alex@example.org"), memberID: member.id)
            XCTAssertEqual(fallback.string, privacy == .incognito ? "Alex" : "alex@example.org")
            XCTAssertEqual(author.string, "Old name")
            let authorColor = try XCTUnwrap(author.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            for style in [UIUserInterfaceStyle.light, .dark] {
                let traits = UITraitCollection(userInterfaceStyle: style)
                let color = link.text.resolvedColor(with: traits)
                XCTAssertEqual(panelCell.nicknameLabel.textColor.resolvedColor(with: traits), UIColor.label.resolvedColor(with: traits))
                XCTAssertEqual((token[.foregroundColor] as? UIColor)?.resolvedColor(with: traits), color)
                XCTAssertEqual(authorColor.resolvedColor(with: traits), color)
                XCTAssertTrue(ChatSearchContrastPolicy.passesBodyText(
                    foreground: link.text, background: link.fill, compatibleWith: traits))
            }
        }
    }

    func testMentionPaletteIsReadableForEveryUsernameHashAndKeepsPersonalHighlight() {
        let chat = groupChat()
        let own = ChatLinkTarget.members(chat.jid, "self-1").mentionColors(in: chat)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            for index in 0..<72 {
                let colors = GroupMentionAppearance.colors(key: "participant-\(index)")
                XCTAssertTrue(ChatSearchContrastPolicy.passesBodyText(
                    foreground: colors.text, background: colors.fill, compatibleWith: traits))
                XCTAssertTrue(ChatSearchContrastPolicy.passesBodyText(
                    foreground: colors.text, background: .systemBackground, compatibleWith: traits))
                XCTAssertNotEqual(own.fill.resolvedColor(with: traits), colors.fill.resolvedColor(with: traits))
            }
        }
    }

    func testRecoloringCaptionWhenPrivacyChangesPreservesSelectionAndMentionID() throws {
        let members = [GroupMember(id: "m", jid: "alex@example.org", nickname: "Alex")]
        func snapshot(_ privacy: GroupPrivacy) -> ComposerMentionSnapshot {
            ComposerMentionSnapshot(owner: "me@example.org", groupJID: "hike@example.org",
                                    selfMemberID: "me", senderRole: .member, members: members, privacy: privacy)
        }
        let open = snapshot(.publicGroup)
        let incognito = snapshot(.incognito)
        let member = try XCTUnwrap(open.candidate(memberID: "m"))
        let text = NSAttributedString(string: "Alex", attributes: [.composerMention: member.mentionEntity])
        let state = ChatAttachmentCaptionState(attributedText: text, groupPrimary: open.groupPrimary, senderRole: .member)
        let caption = ChatAttachmentCaptionInputView()
        caption.mentionSnapshotProvider = { open }
        caption.apply(state)
        caption.textView.selectedRange = NSRange(location: 4, length: 0)
        caption.mentionSnapshotProvider = { incognito }
        let expected = try XCTUnwrap(incognito.candidate(memberID: "m")?.memberColorKey)
        let traits = UITraitCollection(userInterfaceStyle: .light)
        let color = try XCTUnwrap(caption.textView.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
        XCTAssertEqual(color.resolvedColor(with: traits), GroupMentionAppearance.colors(key: expected).text.resolvedColor(with: traits))
        XCTAssertEqual(caption.textView.selectedRange, NSRange(location: 4, length: 0))
        XCTAssertEqual(caption.captionState, state)
        XCTAssertEqual(ComposerMentionSerializer.payload(from: caption.textView.textStorage).groupMentionIntent, .members(["m"]))
        XCTAssertEqual(GroupMentionAppearance.key(groupJID: "hike@example.org", memberID: "m", jid: nil, privacy: .publicGroup), "m")
    }

    func testAuthorMentionAtCaretSeparatesWordsAndKeepsExistingSpaceAndMarkup() throws {
        let candidate = ComposerMentionCandidate(
            memberId: "person", nickname: "Аня", uri: "xmpp:hike@example.org?members;id=person",
            node: nil, jid: nil, secondaryText: "person"
        )
        for (body, position, expected) in [
            ("Приветмир", 6, "Привет Аня мир"),
            ("Привет мир", 6, "Привет Аня мир"),
            ("Привет мир", 7, "Привет Аня мир"),
            ("Привет ", 7, "Привет Аня "),
            ("Привет!", 6, "Привет Аня!")
        ] {
            let input = ModernXabberInputView(frame: .zero)
            input.changeState(to: .normal)
            input.mentionConversationType = .group
            let styled = NSMutableAttributedString(string: body, attributes: input.baseComposerAttributes())
            styled.addAttribute(.underlineStyle, value: 1, range: NSRange(location: 0, length: 6))
            input.textField.attributedText = styled
            input.textField.selectedRange = NSRange(location: position, length: 0)
            XCTAssertTrue(input.insertAuthorMention(candidate))
            XCTAssertEqual(input.currentPayload().body, expected)
            XCTAssertEqual(input.currentPayload().groupMentionIntent, .members(["person"]))
            let text = try XCTUnwrap(input.textField.attributedText)
            XCTAssertEqual(ComposerMentionEditor.mentionRanges(in: text), [NSRange(location: 7, length: 3)])
            XCTAssertEqual(text.attribute(.underlineStyle, at: 2, effectiveRange: nil) as? Int, 1)
            XCTAssertEqual(input.textField.selectedRange.location, expected.hasSuffix("!") ? 10 : 11)
        }
    }

    func testAuthorMentionReplacesAnEntireIntersectedTokenAndSupportsUndoAndRedo() throws {
        let input = ModernXabberInputView(frame: CGRect(x: 0, y: 0, width: 360, height: 50))
        input.changeState(to: .normal)
        input.mentionConversationType = .group
        let scene = try requireHostedForegroundWindowScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        host.view.addSubview(input)
        window.makeKeyAndVisible()
        defer {
            input.textField.resignFirstResponder()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        func candidate(_ id: String) -> ComposerMentionCandidate {
            ComposerMentionCandidate(
                memberId: id, nickname: "Sam", uri: "xmpp:hike@example.org?members;id=\(id)",
                node: nil, jid: nil, secondaryText: id
            )
        }
        let markup = MessageReferenceStorageItem()
        markup.kind = .markup
        markup.range = NSRange(location: 0, length: 2)
        markup.metadata = ["styles": ["bold"]]
        input.setComposerBody("Hi ", references: [markup])
        XCTAssertTrue(input.insertAuthorMention(candidate("original")))
        XCTAssertTrue(input.textField.isFirstResponder)
        let manager = try XCTUnwrap(input.textField.undoManager)
        manager.removeAllActions()
        input.textField.selectedRange = NSRange(location: 4, length: 1)
        XCTAssertTrue(input.insertAuthorMention(candidate("new")))
        XCTAssertEqual(input.currentPayload().body, "Hi Sam ")
        XCTAssertEqual(input.currentPayload().groupMentionIntent, .members(["new"]))
        manager.undo()
        XCTAssertEqual(input.currentPayload().groupMentionIntent, .members(["original"]))
        manager.redo()
        XCTAssertEqual(input.currentPayload().groupMentionIntent, .members(["new"]))
        manager.removeAllActions()
        XCTAssertFalse(input.textView(
            input.textField,
            shouldChangeTextIn: NSRange(location: 0, length: input.textField.textStorage.length),
            replacementText: ""
        ))
        XCTAssertEqual(input.currentPayload().body, "")
        manager.undo()
        XCTAssertEqual(input.currentPayload().groupMentionIntent, .members(["new"]))
        XCTAssertEqual(input.currentPayload().references.first { $0.kind == .markup }?.range, markup.range)
    }

    private func render(_ body: String, _ refs: [ChatAttributedBodyReference] = []) -> NSAttributedString {
        ChatAttributedBodyFormatter.format(body: body, references: refs,
            attributes: [.font: UIFont.systemFont(ofSize: 17), .foregroundColor: UIColor.label], spoilerMode: .timeline)
    }

    private func link(_ token: String, in text: NSAttributedString) -> String? {
        let start = (text.string as NSString).range(of: token).location
        var range = NSRange()
        let value = text.attribute(.link, at: start, effectiveRange: &range)
        if value != nil { XCTAssertEqual((text.string as NSString).substring(with: range), token) }
        return (value as? URL)?.absoluteString ?? value as? String
    }

    func testUnicodeHashtagAndAddressAfterEmoji() {
        let body = "👩‍💻 #поход_2, anna@example.org.\nxabber:chat/hike@example.org! xmpp:anna@example.org"
        let text = render(body)
        XCTAssertEqual(text.string, body)
        XCTAssertEqual(link("#поход_2", in: text)?.removingPercentEncoding, "xabber:search/поход_2")
        XCTAssertEqual(link("anna@example.org", in: text), "xmpp:anna@example.org")
        XCTAssertEqual(link("xabber:chat/hike@example.org", in: text), "xabber:chat/hike@example.org")
        XCTAssertEqual(link("xmpp:anna@example.org", in: text), "xmpp:anna@example.org")
        func color(_ token: String) -> UIColor? {
            text.attribute(.foregroundColor, at: (body as NSString).range(of: token).location, effectiveRange: nil) as? UIColor
        }
        XCTAssertEqual(color("#поход"), color("xabber:"))
        XCTAssertNotEqual(color("#поход"), color("anna@"))
    }

    func testAutoLinksRespectCodeExplicitTargetsAndWordBoundaries() {
        let code = "#скрыто anna@example.org xmpp:a@example.org"
        let body = code + "\n#тег abc#word https://example.org/p#frag"
        let start = code.utf16.count + 1
        let text = render(body, [
            .markup(begin: 0, end: start - 1, styles: [], structure: ["pre":""]),
            .markup(begin: start, end: start + 4, styles: ["uri"], destination: "https://example.net")
        ])
        for value in ["#скрыто", "anna@", "xmpp:", "#word"] { XCTAssertNil(link(value, in: text)) }
        XCTAssertEqual(link("#тег", in: text), "https://example.net")
        XCTAssertEqual(link("https://example.org/p#frag", in: text), "https://example.org/p#frag")
    }

    func testHiddenHashtagRequiresSecondTap() {
        let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 270, height: 50))
        let spy = InlineLinkSpy()
        label.delegate = spy
        let text = render("#поход", [.markup(begin: 0, end: 6, styles: [], structure: ["spoiler":"1"])])
        label.bindMessage(text, primary: "tag", reveals: ChatSpoilerReveals())
        XCTAssertTrue(label.handleGesture(CGPoint(x: 5, y: 10)))
        XCTAssertTrue(spy.urls.isEmpty)
        XCTAssertTrue(label.handleGesture(CGPoint(x: 5, y: 10)))
        XCTAssertEqual(spy.urls.first?.absoluteString.removingPercentEncoding, "xabber:search/поход")
    }
}

private final class InlineLinkSpy: MessageLabelDelegate {
    var urls: [URL] = []
    var mentions: [String] = []
    func didSelectMention(_ url: URL) { mentions.append(url.absoluteString) }
    func didSelectURL(_ url: URL) { urls.append(url) }
}

extension ChatInlineLinkTests {
    func testSupportedInternalDestinationsRejectAmbiguousInput() {
        XCTAssertEqual(ChatLinkTarget("xabber:chat/hike@example.org/m/123"), .chat("hike@example.org", "123"))
        XCTAssertEqual(ChatLinkTarget("xmpp:anna@example.org"), .chat("anna@example.org", nil))
        XCTAssertEqual(ChatLinkTarget("xmpp:hike@example.org?members;id=anna"), .members("hike@example.org", "anna"))
        XCTAssertEqual(ChatLinkTarget("xmpp:hike@example.org?members"), .members("hike@example.org", nil))
        XCTAssertEqual(ChatLinkTarget("xabber:contacts"), .root("contacts"))
        XCTAssertEqual(ChatLinkTarget("xabber:profile"), .profile(nil))
        for bad in ["xabber:unknown", "xabber://chat/any@host.org", "xmpp:a@example.org?message;body=123",
                    "xmpp:anna@example.org/desktop", "xabber:chat/a@example.org/m/", "xmpp:a@@example.org",
                    "xabber:chat/a@example.org%2Fm%2F123", "xabber:search/a%0Ab", "xmpp:room@example.org?members;id="] {
            XCTAssertNil(ChatLinkTarget(bad), bad)
            let text = render(bad)
            XCTAssertFalse(ChatAttributedBodyFormatter.containsLinkAttribute(
                in: NSRange(location: 0, length: text.length), string: text), bad)
        }
    }

    func testMentionAndAddressHaveDifferentTapActions() {
        let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 300, height: 50))
        let spy = InlineLinkSpy()
        label.delegate = spy
        label.enabledDetectors = [.url]
        label.attributedText = render("@Анна", [.mention(begin: 0, end: 5, destination: "xmpp:anna@example.org")])
        XCTAssertTrue(label.handleGesture(CGPoint(x: 8, y: 9)))
        XCTAssertEqual(spy.mentions, ["xmpp:anna@example.org"])
        XCTAssertTrue(spy.urls.isEmpty)
        label.attributedText = render("anna@example.org")
        XCTAssertTrue(label.handleGesture(CGPoint(x: 8, y: 9)))
        XCTAssertEqual(spy.urls.map(\.absoluteString), ["xmpp:anna@example.org"])
    }

    func testCardControllersUseGroupIdentityAndAccount() throws {
        let chat = ChatViewController()
        chat.owner = "me@example.org"
        chat.jid = "hike@example.org"
        chat.conversationType = .group
        let member = try XCTUnwrap(chat.inlineProfileController(for: .members(chat.jid, "m7")) as? GroupchatContactInfoViewController)
        XCTAssertEqual(member.userId, "m7")
        XCTAssertEqual(member.owner, chat.owner)
        XCTAssertEqual(member.jid, chat.jid)
        let all = try XCTUnwrap(chat.inlineProfileController(for: .members(chat.jid, nil)) as? GroupchatMembersListViewController)
        XCTAssertTrue(all.permissionScope.contains("owner"))
        XCTAssertTrue(all.permissionScope.contains("admin"))
        XCTAssertTrue(all.permissionScope.contains("member"))
        XCTAssertTrue(chat.inlineProfileController(for: .profile(chat.owner)) is AccountInfoViewController)
    }
}

extension ChatInlineLinkTests {
    private func groupChat() -> ChatViewController {
        let chat = ChatViewController()
        chat.owner = "me@example.org"
        chat.jid = "hike@example.org"
        chat.conversationType = .group
        chat.canonicalGroupProjectionState = ChatGroupProjectionState(
            pinnedMessageIDs: nil, selfMemberID: "self-1", members: [GroupMember(id: "self-1", role: .member)],
            memberCount: 1, capabilities: GroupCapabilities(
                sendMessages: true, sendMedia: true, addMembers: false, pinMessages: false, changeGroupInfo: false,
                changeGroupSettings: false, changeUserInfo: false, deleteMessages: false, changePermissions: false,
                changeDefaultPermissions: false, blockUsers: false, createAdmins: false),
            isActive: true, isDeleted: false)
        return chat
    }

    func testOwnIdentityIsScopedToCurrentGroup() {
        let chat = groupChat()
        XCTAssertTrue(ChatLinkTarget.members(chat.jid, "self-1").isOwnProfile(in: chat))
        XCTAssertFalse(ChatLinkTarget.members(chat.jid, nil).isOwnProfile(in: chat))
        XCTAssertFalse(ChatLinkTarget.members("other@example.org", "self-1").isOwnProfile(in: chat))
    }

    func testChatAndMessageLinksUseActiveAccount() {
        let chat = groupChat()
        let routes = ChatLinkRouteSpy()
        chat.leftMenuDelegate = routes
        chat.didSelectURL(URL(string: "xabber:chat/anna@example.org/m/123")!)
        XCTAssertEqual(routes.address, "anna@example.org")
        XCTAssertEqual(routes.account, chat.owner)
        XCTAssertEqual(routes.request?.anchor.archivedId, "123")
        XCTAssertNil(routes.request?.anchor.archiveCursor)
        chat.didSelectURL(URL(string: "xabber:contacts")!)
        XCTAssertEqual(routes.root, "contacts")
        chat.didSelectURL(URL(string: "xabber:unknown")!)
        XCTAssertEqual(routes.root, "contacts")
    }

    // TextKit can override the foreground attributes when drawing links.
    private func hasGreenText(in image: UIImage) -> Bool {
        guard let pixels = image.cgImage else { return false }
        let width = pixels.width
        let height = pixels.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return false }
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        for i in stride(from: 0, to: width * height * 4, by: 4) {
            let green = Int(bytes[i + 1])
            if green - Int(bytes[i]) > 60 && green - Int(bytes[i + 2]) > 34 { return true }
        }
        return false
    }

    func testRenderGroupMentionsAndNavigation() throws {
        let chat = groupChat()
        let body = "@Игорь, возьмёшь палатку?\n@Анна, а ты — аптечку?\n\n@все, я возьму аптечку.\nМой JID для связи:\nanna@example.org\n\nВсе детали по тегу #поход\nЧат группы:\nxabber:chat/hike@example.org\n\nДобавил контакт\nxmpp:anna@example.org"
        let refs = [("@Игорь", ";id=self-1"), ("@Анна", ";id=106"), ("@все", "")].map { name, suffix in
            let range = (body as NSString).range(of: name)
            return ChatAttributedBodyReference.mention(begin: range.location, end: NSMaxRange(range),
                                                       destination: "xmpp:hike@example.org?members" + suffix)
        }
        let text = render(body, refs)
        let size = CGSize(width: 314, height: ceil(text.boundingRect(with: CGSize(width: 314, height: CGFloat.greatestFiniteMagnitude),
                                                                       options: [.usesLineFragmentOrigin], context: nil).height))
        for style in [UIUserInterfaceStyle.light, .dark] {
            let window = UIWindow(frame: CGRect(origin: .zero, size: size))
            window.overrideUserInterfaceStyle = style
            let label = MessageLabel(frame: window.bounds)
            label.delegate = chat
            label.enabledDetectors = [.url]
            window.addSubview(label)
            window.isHidden = false
            defer { window.isHidden = true }
            label.bindMessage(text, primary: "links", reveals: nil)
            label.layoutIfNeeded()
            label.traitCollection.performAsCurrent {
                let image = UIGraphicsImageRenderer(size: CGSize(width: size.width + 24, height: size.height + 24)).image { ctx in
                    (style == .light ? UIColor(red: 0.84, green: 1, blue: 0.73, alpha: 1) : UIColor(white: 0.14, alpha: 1)).setFill()
                    ctx.fill(label.bounds.insetBy(dx: -24, dy: -24))
                    ctx.cgContext.translateBy(x: 12, y: 12)
                    label.layer.render(in: ctx.cgContext)
                }
                XCTAssertTrue(hasGreenText(in: image))
                let attachment = XCTAttachment(image: image)
                attachment.name = style == .light ? "Links-Light" : "Links-Dark"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}

private final class ChatLinkRouteSpy: LeftMenuSelectRootScreenDelegate {
    var address: String?
    var account: String?
    var request: ChatOpenMessageRequest?
    var root: String?
    func selectRootScreenAndCategory(screen key: String, category: String?) -> Bool {
        root = key
        return true
    }
    func openChatlistWithChat(owner: String, jid: String, conversationType: ClientSynchronizationManager.ConversationType,
                              openMessageRequest: ChatOpenMessageRequest?, navigationSource: ChatOpenNavigationSource,
                              configure: ((ChatViewController?) -> Void)?) -> Bool {
        address = jid
        account = owner
        request = openMessageRequest
        return true
    }
}

extension ChatInlineLinkTests {
    func testHashtagActivatesSearchInCurrentGroup() {
        let chat = groupChat()
        chat.didSelectURL(URL(string: "xabber:search/%D1%82%D0%B5%D0%B3")!)
        XCTAssertTrue(chat.inSearchMode.value)
        XCTAssertEqual(chat.searchBar.text, "#тег")
        XCTAssertEqual(chat.jid, "hike@example.org")
    }

    func testWrappedJIDOpensSameChatOnSecondLine() {
        let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 110, height: 150))
        let spy = InlineLinkSpy()
        label.delegate = spy
        label.lineBreakMode = .byCharWrapping
        label.numberOfLines = 0
        let address = "longusernameforwrapping@example.org"
        label.attributedText = render(address)
        XCTAssertTrue(label.handleGesture(CGPoint(x: 8, y: 30)))
        XCTAssertEqual(spy.urls.first?.absoluteString, "xmpp:" + address)
    }
}
