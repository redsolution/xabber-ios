import MaterialComponents.MDCPalettes
import UIKit
import XMPPFramework

/// A display link can navigate locally but cannot perform an XMPP command.
enum ChatLinkTarget: Equatable {
    case chat(String, String?)
    case profile(String?)
    case members(String, String?)
    case search(String)
    case root(String)
    case settings
    case settingsSection(ChatSettingsSection)

    private static let tag = try? NSRegularExpression(pattern: #"^[\p{L}\p{N}_]{1,100}$"#)

    init?(_ raw: String) {
        guard let value = raw.removingPercentEncoding,
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !value.contains("#"), !value.contains("\\"),
              let separator = value.firstIndex(of: ":") else { return nil }
        let path = String(value[value.index(after: separator)...])
        var parts = path.components(separatedBy: "/")
        guard raw.filter({ $0 == "/" }).count == parts.count - 1 else { return nil }
        switch value[..<separator].lowercased() {
        case "xmpp":
            let tokens = path.components(separatedBy: "?")
            guard parts.count == 1, let jid = Self.jid(tokens[0]) else { return nil }
            if tokens.count == 1 { self = .chat(jid, nil); return }
            guard tokens.count == 2 else { return nil }
            if tokens[1] == "members" { self = .members(jid, nil); return }
            guard let id = GroupMessageMentionsCodec.canonicalMentionMemberID(from: value) else { return nil }
            self = .members(jid, id)
        case "xabber":
            guard !path.contains("?") else { return nil }
            if let colon = parts[0].firstIndex(of: ":") {
                let verb = parts[0][..<colon].lowercased()
                guard ["chat", "profile", "settings"].contains(verb) else { return nil }
                parts = [verb, String(parts[0].dropFirst(verb.count + 1))] + parts.dropFirst()
            }
            let verb = parts[0].lowercased()
            switch verb {
            case "chats", "archive", "calls", "contacts", "groups", "notifications", "saved":
                guard parts.count == 1 else { return nil }
                self = .root(verb == "chats" ? "chat" : verb)
            case "about":
                guard parts.count == 1 else { return nil }
                self = .settingsSection(.about)
            case "settings":
                if parts.count == 1 { self = .settings; return }
                guard parts.count == 2 else { return nil }
                let name = parts[1].lowercased()
                if name == "profile" || name == "account" { self = .profile(nil); return }
                guard let section = ChatSettingsSection(rawValue: name == "appearance" ? "interface" : name) else { return nil }
                self = .settingsSection(section)
            case "profile":
                if parts.count == 1 { self = .profile(nil); return }
                guard parts.count == 2, let jid = Self.jid(parts[1]) else { return nil }
                self = .profile(jid)
            case "chat":
                guard parts.count == 2 || (parts.count == 4 && parts[2] == "m" && !parts[3].isEmpty),
                      let jid = Self.jid(parts[1]) else { return nil }
                self = .chat(jid, parts.count == 4 ? parts[3] : nil)
            case "search":
                guard parts.count == 2, Self.tag?.firstMatch(in: parts[1], range: NSRange(location: 0, length: parts[1].utf16.count)) != nil else { return nil }
                self = .search("#" + parts[1])
            default:
                guard parts.count == 1, let jid = Self.jid(path) else { return nil }
                self = .chat(jid, nil)
            }
        default: return nil
        }
    }

    private static func jid(_ value: String) -> String? {
        guard value.components(separatedBy: "@").count == 2,
              !value.contains(":"), !value.contains("%"), !value.contains(";"),
              let jid = XMPPJID(string: value), jid.user?.isEmpty == false,
              !jid.domain.isEmpty, jid.resource == nil else { return nil }
        return jid.bare
    }
}

enum ChatInlineLinks {
    static let reserved = NSAttributedString.Key("xabber.reservedURI")
    static let mention = NSAttributedString.Key("xabber.mention")
    static let navigation = NSAttributedString.Key("xabber.navigation")
    static let blue = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.41, green: 0.75, blue: 1, alpha: 1)
            : UIColor(red: 0, green: 0.32, blue: 0.77, alpha: 1)
    }
    static let green = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.42, green: 0.9, blue: 0.59, alpha: 1)
            : UIColor(red: 0.02, green: 0.38, blue: 0.16, alpha: 1)
    }

    private static let pattern = try? NSRegularExpression(
        pattern: #"(?<![^\s(\[{«“<"'])(?:#[\p{L}\p{N}_]{1,100}(?![\p{L}\p{N}_])|(?:xmpp|xabber):[^\s<>"']+|[a-z0-9._%+-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)+(?![a-z0-9-]|\.[a-z0-9]|:\S))"#,
        options: .caseInsensitive
    )

    // Keep in sync with Web markup.js. NSDataDetector varies by OS for these TLDs.
    private static let fileExtensions: Set<String> = ["md", "sh", "py", "rs", "java", "so", "zip", "mov"]
    private static let qualifiedDomain = try? NSRegularExpression(
        pattern: #"(?<![^\s(\[{«“<"'])(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?:"# +
            fileExtensions.sorted().joined(separator: "|") +
            #")(?::[0-9]{1,5})?(?:[/?#][^\s<>"']*)?(?=$|\s|[.,;!)\]}،。»”>"'](?![a-z0-9]))"#,
        options: .caseInsensitive
    )

    static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return url.host?.isEmpty == false
    }

    private static func isFilename(_ token: String) -> Bool {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && fileExtensions.contains(parts[1].lowercased())
            && token.rangeOfCharacter(from: CharacterSet(charactersIn: ":/?#")) == nil
    }

    static func allowsAutomaticLink(_ match: NSTextCheckingResult, in text: String) -> Bool {
        guard match.resultType == .link else { return true }
        guard let url = match.url, isWebURL(url) else { return false }
        return !isFilename((text as NSString).substring(with: match.range))
    }

    private static func detectQualifiedDomains(in text: NSMutableAttributedString, range full: NSRange) {
        let body = text.string
        qualifiedDomain?.enumerateMatches(in: body, range: full) { match, _, _ in
            guard let match else { return }
            var token = (body as NSString).substring(with: match.range)
            var extraClosings = token.reduce(0) { $0 + ($1 == ")" ? 1 : $1 == "(" ? -1 : 0) }
            while let last = token.last, ".,;!)]}،。»”".contains(last) {
                if last == ")" {
                    guard extraClosings > 0 else { break }
                    extraClosings -= 1
                }
                token.removeLast()
            }
            let range = NSRange(location: match.range.location, length: token.utf16.count)
            guard !isFilename(token), let url = URL(string: "http://" + token),
                  !ChatAttributedBodyFormatter.suppressesDetection(in: text, range: range),
                  !ChatAttributedBodyFormatter.containsLinkAttribute(in: range, string: text) else { return }
            text.addAttribute(.link, value: url, range: range)
        }
    }

    static func detect(in text: NSMutableAttributedString) {
        let body = text.string
        if body.contains(".") { detectQualifiedDomains(in: text, range: NSRange(location: 0, length: text.length)) }
        guard body.contains("@") || body.contains("#") || body.contains(":") else { return }
        let full = NSRange(location: 0, length: text.length)
        pattern?.enumerateMatches(in: body, range: full) { match, _, _ in
            guard let match else { return }
            let raw = (body as NSString).substring(with: match.range)
            let token = String(raw.reversed().drop(while: { ".,;!?)]}،。»”".contains($0) }).reversed())
            let range = NSRange(location: match.range.location, length: token.utf16.count)
            guard !ChatAttributedBodyFormatter.suppressesDetection(in: text, range: range),
                  !ChatAttributedBodyFormatter.containsLinkAttribute(in: range, string: text) else { return }
            let destination: String
            let bare = !token.hasPrefix("#") && !token.contains(":")
            if bare {
                destination = "xmpp:" + token
            } else if token.hasPrefix("#") {
                destination = "xabber:search/" + token.dropFirst()
            } else {
                destination = token
            }
            guard ChatLinkTarget(destination) != nil,
                  let encoded = destination.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.union(CharacterSet(charactersIn: "%"))),
                  let url = URL(string: encoded) else {
                // Keep system detectors from opening an address embedded in an unsupported command.
                if token.contains(":") { text.addAttribute(reserved, value: true, range: match.range) }
                return
            }
            text.addAttributes([.link: url, navigation: true, .foregroundColor: bare ? blue : green], range: range)
        }
    }
}

enum GroupMentionAppearance {
    typealias Colors = (text: UIColor, fill: UIColor)

    static func visibleLabel(_ text: String?, privacy: GroupPrivacy?) -> String? {
        ComposerMentionSnapshot.safeName(text, privacy: privacy)
    }

    static func key(groupJID: String, memberID: String, jid: String?, privacy: GroupPrivacy?) -> String {
        if privacy == .incognito {
            return GroupStorageKey.bareJID(groupJID) + "|" + memberID
        }
        let address = jid.map(GroupStorageKey.bareJID) ?? ""
        return address.isEmpty ? memberID : address
    }

    @MainActor
    static func colors(key: String, personal: Bool = false, owner: String? = nil) -> Colors {
        let palette: MDCPalette
        if personal {
            palette = AccountColorManager.shared.accounts.first { $0.jid == owner }?.color.palette ?? .blue
        } else {
            palette = ChatViewController.getUsernamePalette(for: key)
        }
        let lightFill: UIColor = personal ? palette.tint100 : palette.tint50
        let darkFill = tone(palette.tint900, factor: personal ? 0.42 : 0.28)
        let lightText = readable(palette.tint900, on: lightFill, dark: false)
        let darkText = readable(palette.tint200, on: darkFill, dark: true)
        return (
            UIColor { $0.userInterfaceStyle == .dark ? darkText : lightText },
            UIColor { $0.userInterfaceStyle == .dark ? darkFill : lightFill }
        )
    }

    // Some yellow and orange palette shades need extra contrast at text size.
    private static func readable(_ base: UIColor, on fill: UIColor, dark: Bool) -> UIColor {
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        for factor: CGFloat in [1, 0.8, 0.6, 0.4] {
            let color = tone(base, factor: factor, white: dark)
            if ChatSearchContrastPolicy.passesBodyText(foreground: color, background: fill, compatibleWith: traits) {
                return color
            }
        }
        return dark ? .white : .black
    }

    private static func tone(_ color: UIColor, factor: CGFloat, white: Bool = false) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return color }
        let offset: CGFloat = white ? 1 - factor : 0
        return UIColor(red: offset + r * factor, green: offset + g * factor, blue: offset + b * factor, alpha: 1)
    }

    @MainActor
    static func colors(for entity: ComposerMentionEntity, chat: ChatViewController? = nil,
                       snapshot: ComposerMentionSnapshot? = nil) -> Colors {
        guard !entity.isMentionAll else { return (.label, .systemGray4) }
        if let target = ChatLinkTarget(entity.uri), let chat { return target.mentionColors(in: chat) }
        if let current = snapshot?.candidate(memberID: entity.memberId), current.uri == entity.uri,
           let key = current.memberColorKey { return colors(key: key) }
        return colors(key: entity.memberColorKey ?? entity.jid.map(GroupStorageKey.bareJID) ?? entity.memberId)
    }

    @MainActor
    static func refreshTokens(in editor: UITextView, chat: ChatViewController? = nil,
                              snapshot: ComposerMentionSnapshot? = nil) {
        let storage = editor.textStorage
        guard storage.length > 0, editor.markedTextRange == nil else { return }
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.enumerateAttribute(.composerMention, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let entity = value as? ComposerMentionEntity else { return }
            let style = colors(for: entity, chat: chat, snapshot: snapshot)
            storage.addAttributes([.foregroundColor: style.text, .backgroundColor: style.fill], range: range)
        }
    }
}

extension ChatLinkTarget {
    @MainActor
    func isOwnProfile(in chat: ChatViewController) -> Bool {
        switch self {
        case .chat(let jid, _): return jid == chat.owner
        case .profile(let jid): return jid == nil || jid == chat.owner
        case .members(let group, let id):
            guard let id, GroupStorageKey.bareJID(group) == GroupStorageKey.bareJID(chat.jid),
                  let state = chat.canonicalGroupProjectionState, state.selfMemberID == id else { return false }
            return state.groupPrimary == nil || state.groupPrimary == GroupStorageKey.groupPrimary(owner: chat.owner, groupJID: group)
        default: return false
        }
    }

    @MainActor
    func mentionColors(in chat: ChatViewController?) -> (text: UIColor, fill: UIColor) {
        let identity: String?
        switch self {
        case .members(let group, let id):
            guard let id else { return (.label, .systemGray4) }
            let sameGroup = chat.map { GroupStorageKey.bareJID($0.jid) == GroupStorageKey.bareJID(group) } == true
            let state = sameGroup ? chat?.mentionGroupState : nil
            identity = GroupMentionAppearance.key(
                groupJID: group, memberID: id, jid: state?.members.first { $0.id == id }?.jid,
                privacy: state == nil ? .incognito : state?.privacy
            )
        case .chat(let jid, _): identity = jid
        case .profile(let jid): identity = jid
        default: identity = nil
        }
        guard let identity else { return (.label, .systemGray4) }
        let personal = chat.map { isOwnProfile(in: $0) } ?? false
        return GroupMentionAppearance.colors(key: identity, personal: personal, owner: chat?.owner)
    }
}

extension ChatViewController {
    func groupAuthorText(_ text: NSAttributedString, memberID: String) -> NSAttributedString {
        let styled = NSMutableAttributedString(attributedString: text)
        if let state = mentionGroupState, GroupMentionAppearance.visibleLabel(text.string, privacy: state.privacy) == nil {
            let nickname = state.members.first { $0.id == memberID }?.nickname
            let safe = GroupMentionAppearance.visibleLabel(nickname, privacy: state.privacy) ?? ""
            styled.replaceCharacters(in: NSRange(location: 0, length: styled.length),
                                     with: safe.isEmpty ? memberID : safe)
        }
        let color = ChatLinkTarget.members(jid, memberID).mentionColors(in: self).text
        styled.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: styled.length))
        return styled
    }

    func refreshGroupMentionColors() {
        guard isViewLoaded else { return }
        for case let cell as TextMessageCell in messagesCollectionView.visibleCells {
            cell.refreshAuthorColor()
            cell.messageLabel.refreshMentionColors()
        }
        if let input = xabberInputView { GroupMentionAppearance.refreshTokens(in: input.textField, chat: self) }
    }

    func openInlineLink(_ route: ChatLinkTarget) {
        guard !owner.isEmpty, !isInSelectionMode.value, presentedViewController == nil else { return }
        if let controller = inlineProfileController(for: route) {
            showStacked(controller, in: self)
            return
        }
        switch route {
        case let .chat(target, archivedId):
            openLinkedChat(owner: owner, jid: target, type: linkedConversationType(owner: owner, jid: target),
                           archivedId: archivedId)
        case .search(let tag):
            activateSearchModeFromExternalRoute(activateKeyboard: false, initialQuery: tag)
            submitSearchTextFromSearchInput(tag)
        case .root(let screen):
            leftMenuDelegate?.selectRootScreenAndCategory(screen: screen, category: nil)
        case .settings, .settingsSection:
            let settings = SettingsViewController()
            if case .settingsSection(let section) = route {
                settings.initialChatSection = (section, owner)
            }
            settings.owner = owner
            settings.jid = owner
            showModal(settings, parent: self)
        case .profile, .members: break
        }
    }

    func inlineProfileController(for route: ChatLinkTarget) -> UIViewController? {
        if route.isOwnProfile(in: self) {
            let profile = AccountInfoViewController()
            profile.owner = owner
            profile.configureTokens(for: owner)
            return profile
        }
        switch route {
        case .members(let group, let memberID):
            if let memberID {
                let profile = GroupchatContactInfoViewController()
                profile.owner = owner
                profile.jid = group
                profile.userId = memberID
                return profile
            }
            let members = GroupchatMembersListViewController()
            members.owner = owner
            members.jid = group
            members.permissionScope = "owner,admin,member"
            return members
        case .profile(let target?):
            let type = linkedConversationType(owner: owner, jid: target)
            if type == .group {
                let group = GroupchatInfoViewController()
                group.owner = owner
                group.jid = target
                group.footerView.chatsDelegate = self
                group.chatStateDelegate = self
                group.leftMenuDelegate = leftMenuDelegate
                return group
            }
            let contact = ContactInfoViewController()
            contact.owner = owner
            contact.jid = target
            contact.conversationType = type
            contact.footerView.chatsDelegate = self
            contact.chatStateDelegate = self
            contact.leftMenuDelegate = leftMenuDelegate
            return contact
        default: return nil
        }
    }
}
