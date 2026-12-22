import UIKit
import XCTest
@testable import xabber

@MainActor
final class ChatLinkRecognitionTests: XCTestCase {
    private func render(_ input: String, _ refs: [ChatAttributedBodyReference] = []) -> NSAttributedString {
        ChatAttributedBodyFormatter.format(body: input, references: refs,
            attributes: [.font: UIFont.systemFont(ofSize: 17)], spoilerMode: .timeline)
    }

    private func links(_ text: NSAttributedString) -> [String: String] {
        var result: [String: String] = [:]
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            result[(text.string as NSString).substring(with: range)] = (value as? URL)?.absoluteString ?? value as? String
        }
        return result
    }

    func testFilenameExtensionsAreInertInBothDetectors() {
        for file in ["README.md", "install.sh", "main.py", "a.rs", "Main.java", "lib.so", "File.ZIP", "video.mov"] {
            XCTAssertTrue(links(render("📎 " + file + ",")).isEmpty, file)
            let label = MessageLabel(frame: CGRect(x: 0, y: 0, width: 280, height: 45))
            label.enabledDetectors = [.url]
            label.attributedText = NSAttributedString(string: file, attributes: [.font: UIFont.systemFont(ofSize: 17)])
            XCTAssertFalse(label.handleGesture(CGPoint(x: 6, y: 9)), file)
        }
    }

    func testSchemePathQueryAndSubdomainsStayActive() {
        let input = "📎 README.md https://example.md bar.sh/install docs.example.md allegro.pl x.md?x=1 readme.md#intro lib.so:8080"
        let found = links(render(input))
        XCTAssertNil(found["README.md"])
        for host in ["bar.sh/install", "docs.example.md", "allegro.pl", "x.md?x=1", "readme.md#intro", "lib.so:8080"] {
            XCTAssertEqual(found[host], "http://" + host, host)
        }
        XCTAssertEqual(found["https://example.md"], "https://example.md")
    }

    func testExplicitFilenameAndCode() {
        let text = "a.rs docs.example.md xabber:about"
        let result = render(text, [
            .markup(begin: 0, end: 4, styles: ["uri"], destination: "https://example.org/a.rs"),
            .markup(begin: 5, end: text.utf16.count, styles: [], structure: ["pre":""])
        ])
        XCTAssertEqual(links(result), ["a.rs":"https://example.org/a.rs"])
    }

    func testChatAliasesPreserveMessageIdentity() {
        XCTAssertEqual(ChatLinkTarget("xabber:chat:anna@example.org/m/123"), .chat("anna@example.org", "123"))
        XCTAssertEqual(ChatLinkTarget("xabber:anna@example.org"), .chat("anna@example.org", nil))
        XCTAssertEqual(ChatLinkTarget("xabber:profile:anna@example.org"), .profile("anna@example.org"))
        XCTAssertEqual(ChatLinkTarget("XABBER:CHAT/anna%40example.org"), .chat("anna@example.org", nil))
        let found = links(render("👋 xabber:chat:anna@example.org, xabber:profile:anna@example.org! xabber:anna@example.org."))
        XCTAssertEqual(found.count, 3)
        for (label, url) in found { XCTAssertEqual(label, url) }
    }

    func testUnsafeTargetsCannotFallThroughToSystemDetector() {
        for bad in ["xabber:settings/unknown", "xabber:settings/about/extra", "xabber:chat:foo@example.org/desktop",
                    "xmpp:anna@example.org?message;body=hello", "xabber:chat:foo@example.org%2Fm%2F123",
                    "xabber:unknown:foo@example.org", "xabber:chat:foo@example.org?x", "xabber:profile:"] {
            XCTAssertNil(ChatLinkTarget(bad), bad)
            XCTAssertTrue(links(render(bad)).isEmpty, bad)
        }
        for destination in ["javascript:alert(1)", "file:///etc/hosts", "data:text/plain,x", "xabber:unknown"] {
            let ref = ChatAttributedBodyReference.markup(begin: 0, end: 11, styles: ["uri"], destination: destination)
            XCTAssertTrue(links(render("example.org", [ref])).isEmpty, destination)
        }
    }

    func testSettingsShortcutsAndAccountContext() {
        XCTAssertEqual(ChatLinkTarget("xabber:about"), .settingsSection(.about))
        XCTAssertEqual(ChatLinkTarget("xabber:settings:appearance"), .settingsSection(.interface))
        XCTAssertEqual(ChatLinkTarget("xabber:settings/account"), .profile(nil))
        XCTAssertEqual(ChatLinkTarget("xabber:settings/profile"), .profile(nil))
        XCTAssertEqual(ChatLinkTarget("xabber:notifications"), .root("notifications"))
        for section in ChatSettingsSection.allCases {
            let token = "xabber:settings/" + section.rawValue
            XCTAssertEqual(ChatLinkTarget(token), .settingsSection(section))
            XCTAssertEqual(links(render(token)), [token: token])
        }
        let settings = SettingsViewController()
        let owner = "second@example.org"
        XCTAssertTrue(settings.settingsController(for: .about, owner: owner) is SettingsAboutWebViewController)
        XCTAssertTrue(settings.settingsController(for: .notifications, owner: owner) is NotificationsSettingsViewController)
        let security = settings.settingsController(for: .security, owner: owner) as? SecuritySettingsViewController
        XCTAssertEqual(security?.jid, owner)
        let privacy = settings.settingsController(for: .privacy, owner: owner) as? PrivacySettingsViewController
        XCTAssertEqual(privacy?.recordingOwners, [owner])
    }

    func testOpeningSettingsConsumesRouteOnce() {
        let settings = SettingsViewController()
        settings.jid = "first@example.org"
        settings.initialChatSection = (.privacy, "second@example.org")
        let privacy = settings.takeInitialChatController() as? PrivacySettingsViewController
        XCTAssertEqual(privacy?.recordingOwners, ["second@example.org"])
        XCTAssertNil(settings.takeInitialChatController())
    }

    func testPunctuationIsOutsideLinkAndBalancedPathIsPreserved() {
        let found = links(render("(docs.example.md), (bar.sh/a_(b)). «xabber:about»"))
        XCTAssertEqual(found, ["docs.example.md": "http://docs.example.md",
                               "bar.sh/a_(b)": "http://bar.sh/a_(b)", "xabber:about": "xabber:about"])
    }
}
