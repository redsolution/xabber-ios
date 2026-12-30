import RealmSwift
import UIKit
import XCTest
import XMPPFramework
@testable import xabber

final class ChatLinkPreviewTests: XCTestCase {
    let url = "https://trail.example/ladoga"

    func reference(_ target: String, begin: Int = 0, end: Int = 0, extra: String = "") -> String {
        """
        <reference xmlns="https://xabber.com/protocol/references" type="mutable" begin="\(begin)" end="\(end)">
          <ogp xmlns="https://xabber.com/protocol/ogp" url="\(target)">
            <meta property="og:title" content="Ладожские шхеры"/>
            <meta property="og:description" content="Маршрут на два дня"/>
            \(extra)
          </ogp>
        </reference>
        """
    }

    func parse(_ body: String, _ refs: String) throws -> [MessageReferenceStorageItem] {
        let stanza = try XMPPMessage(xmlString: """
        <message xmlns="jabber:client" type="chat" from="a@example.org" to="b@example.org">
        <body>\(body)</body>\(refs)</message>
        """)
        return parseReferences(stanza, primary: "ogp", jid: "a@example.org", owner: "b@example.org")
    }

    func testWebZeroRangeResolvesOnlyOneWholeURL() throws {
        let body = "🎒 " + url
        let refs = try parse(body, reference(url))
        let card = try XCTUnwrap(refs.first)
        XCTAssertEqual(card.kind_, "ogp")
        XCTAssertEqual(card.range, (body as NSString).range(of: url))
        XCTAssertEqual(card.metadata?["og:title"] as? String, "Ладожские шхеры")
        XCTAssertNil(card.url)
        for text in [url + " " + url, url + "/wrong", "https://other.example/?next=" + url, "no link"] {
            XCTAssertTrue(try parse(text, reference(url)).isEmpty, text)
        }
    }

    func testNoCardForFilenamesOrPartialReferences() throws {
        XCTAssertTrue(try parse("notes.md", reference("http://notes.md")).isEmpty)
        let missing = reference(url).replacingOccurrences(of: " end=\"0\"", with: "")
        XCTAssertTrue(try parse(url, missing).isEmpty)
    }

    func testExplicitRangeAndXMLCharacters() throws {
        let escaped = "https://trail.example/?a=1&amp;b=2"
        let ref = reference(escaped, begin: 6, end: 6 + escaped.count)
        let result = try XCTUnwrap(parse("&amp; " + escaped, ref).first)
        XCTAssertEqual(result.begin, 2)
        XCTAssertEqual(result.end, 2 + escaped.count - 4)
    }

    func testRejectsMismatchedAndMalformedPayloads() throws {
        for ref in [reference("https://other.example"), reference(url, end: 5),
                    reference(url).replacingOccurrences(of: "mutable", with: "decoration"),
                    reference(url).replacingOccurrences(of: "protocol/ogp", with: "protocol/other"),
                    reference(url).replacingOccurrences(of: "</reference>", with: "<ogp xmlns='https://xabber.com/protocol/ogp'/></reference>")] {
            XCTAssertTrue(try parse(url, ref).isEmpty)
        }
        for bad in ["javascript:alert(1)", "file:///etc/hosts", "https://user:pass@example.org"] {
            XCTAssertTrue(try parse(bad, reference(bad)).isEmpty)
        }
    }
}

extension ChatLinkPreviewTests {
    func testCardUsesBodyHostWithSafeImageAndDoesNotExposeSpoilerOrCode() throws {
        let extra = """
        <meta property="og:url" content="https://other.example/"/>
        <meta property="og:image" content="file:///private/file"/>
        """
        let refs = try parse(url, reference(url, extra: extra))
        let snapshots = refs.map(ChatMessageReferenceSnapshot.init)
        let plain = NSAttributedString(string: url)
        let cards = ChatLinkPreview.cards(in: .attributedText(plain), references: snapshots + snapshots)
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards.first?.url.absoluteString, url)
        XCTAssertNil(cards.first?.image)
        for key in ["spoiler", "pre", "markdown"] {
            let text = ChatAttributedBodyFormatter.format(body: url, references: [
                .markup(begin: 0, end: url.utf16.count, styles: [], structure: [key: "1"])
            ], attributes: [.font: UIFont.systemFont(ofSize: 17)], spoilerMode: .timeline)
            XCTAssertTrue(ChatLinkPreview.cards(in: .attributedText(text), references: snapshots).isEmpty, key)
        }
        let other = NSAttributedString(string: url, attributes: [.link: "https://other.example"])
        XCTAssertTrue(ChatLinkPreview.cards(in: .attributedText(other), references: snapshots).isEmpty)
        XCTAssertTrue(ChatLinkPreview.cards(in: .attributedText(NSAttributedString(string: url + "/extra")),
                                            references: snapshots).isEmpty)
    }

    func testNoDirectPreviewDownloadWhenProxyIsDisabled() async throws {
        let router = PrivacyProxyMediaRouter(context: { _ in
            .init(policy: .manual, localEnabled: false, premium: false, endpoint: nil, trustedHosts: [])
        }, resolveExternal: { _, _ in XCTFail("Proxy is disabled"); throw URLError(.unsupportedURL) })
        do {
            _ = try await router.resolveLinkPreviewImage(URL(string: url)!, owner: "b@example.org")
            XCTFail("Must never route a preview to the original site")
        } catch PrivacyProxyMediaRouter.RoutingError.unavailable {}
    }

    func testMultipleCardsFollowBodyOrderAndUseFullWidthForLargeText() throws {
        let other = "https://trail.example/neva"
        let extra = #"<meta property="og:image" content="https://image.example/photo.jpg"/><meta property="og:image:width" content="500"/><meta property="og:image:height" content="700"/>"#
        let body = url + " " + other
        let refs = try parse(body, reference(other) + reference(url, extra: extra))
        let cards = ChatLinkPreview.cards(in: .attributedText(NSAttributedString(string: body)),
                                          references: refs.map(ChatMessageReferenceSnapshot.init))
        XCTAssertEqual(cards.map { $0.url.absoluteString }, [url, other])
        let first = try XCTUnwrap(cards.first)
        let large = ChatLinkPreviewLayout(first, width: 300, category: .accessibilityExtraLarge)
        XCTAssertEqual(large.style, .banner)
        XCTAssertGreaterThan(large.titleFrame.minY, large.imageFrame.maxY)
        XCTAssertGreaterThan(large.height, large.domainFrame.maxY)
    }

    func testImageVariantsAndTextLimits() throws {
        for (width, height, style) in [(1200, 600, "banner"), (500, 700, "thumbnail"),
                                       (72, 72, "text"), (0, 0, "banner")] {
            let item = try XCTUnwrap(ChatLinkPreview(metadata: [
                "url": url, "og:title": "Title", "og:description": String(repeating: "Description ", count: 80),
                "og:image": "https://image.example/cover", "og:image:width": String(width),
                "og:image:height": String(height)
            ]))
            let layout = ChatLinkPreviewLayout(item, width: 312, category: .large)
            XCTAssertEqual(layout.style.rawValue, style)
            XCTAssertLessThanOrEqual(layout.descriptionFrame.height, 60)
            XCTAssertGreaterThan(layout.domainFrame.minY, layout.descriptionFrame.maxY)
            XCTAssertLessThanOrEqual(layout.imageFrame.maxX, 312)
        }
    }
}

extension ChatLinkPreviewTests {
    @MainActor
    func testCardLayoutReservesFooterAndClearsOnReuse() throws {
        let owner = "me@example.org", jid = "you@example.org", outgoing = false
        let text = NSAttributedString(string: url, attributes: [.font: UIFont.systemFont(ofSize: 17)])
        let card = try XCTUnwrap(ChatLinkPreview(metadata: ["url": url, "og:title": "Test"]))
        var item = ChatViewController.Datasource(
            primary: "archive-test", jid: jid, owner: owner, outgoing: outgoing, sender: Sender(id: jid, displayName: "A"),
            messageId: "archive-test", sentDate: Date(), editDate: nil, kind: .attributedText(text),
            withAuthor: false, withAvatar: false, error: false, errorType: "", canPinMessage: false,
            canEditMessage: false, canDeleteMessage: true, forwards: [], isOutgoing: outgoing, isEdited: false,
            groupchatAuthorRole: "", groupchatAuthorId: "", groupchatAuthorNickname: "", groupchatAuthorBadge: "",
            isHasAttachedMessages: false, isDownloaded: true, state: .deliver, searchString: nil, burnDate: -1,
            afterburnInterval: -1, archivedId: "200", queryIds: nil, isRead: true, images: [], videos: [],
            files: [], audios: [], timeMarkerText: NSAttributedString(string: "11:23"), indicator: .none, avatarUrl: nil, linkPreviews: [card])
        let context = ChatMessageLayoutContext(width: 390,
            contentSizeCategory: UIContentSizeCategory.large.rawValue, localeIdentifier: "ru_RU",
            interfaceStyleRawValue: UIUserInterfaceStyle.light.rawValue,
            messageStyle: "bubble", cornerRadius: "16", avatarMode: "bottom")
        let layout = ChatMessageLayoutCalculator.measure(item, context)
        let attributes = MessagesCollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
        attributes.frame = CGRect(origin: .zero, size: layout.cellSize)
        layout.apply(to: attributes)
        let cell = TextMessageCell(frame: attributes.frame)
        cell.configureForAppearancePreview(with: item)
        cell.apply(attributes)
        let view = try XCTUnwrap(cell.linkPreviewContainer.subviews.first)
        XCTAssertGreaterThan(view.frame.height, 30)
        XCTAssertGreaterThanOrEqual(cell.linkPreviewContainer.frame.minY, cell.labelContainer.frame.maxY)
        XCTAssertGreaterThanOrEqual(cell.timeMarker.frame.minY, cell.linkPreviewContainer.frame.maxY)
        let preview = try XCTUnwrap(view as? ChatLinkPreviewView)
        var taps = 0
        preview.openLink = { taps += 1; return true }
        let point = view.convert(CGPoint(x: 8, y: 8), to: cell.messageContainerView)
        XCTAssertTrue(cell.cellContentView(canHandle: point))
        XCTAssertTrue(preview.accessibilityActivate())
        XCTAssertEqual(taps, 2)
        item.linkPreviews = []
        let plain = ChatMessageLayoutCalculator.measure(item, context)
        XCTAssertGreaterThanOrEqual(layout.cellSize.height - plain.cellSize.height, view.frame.height)
        cell.prepareForReuse()
        XCTAssertTrue(cell.linkPreviewContainer.subviews.isEmpty)
    }
}

extension ChatLinkPreviewTests {
    func testStoredWebPreviewOnlyForOriginalBody() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let item = MessageStorageItem()
        item.owner = "b@example.org"
        item.opponent = "a@example.org"
        item.messageId = "stored"
        item.conversationType = .regular
        item.displayAs = .text
        item.body = url
        item.updatePrimary()
        let stored = MessageStanzaStorageItem()
        let xml = """
        <message xmlns="jabber:client" from="a@example.org" to="b@example.org" type="chat">
        <body>\(url)</body>\(reference(url))
        </message>
        """
        stored.set(item.messageId, for: item.owner, with: xml, at: Date(), primary: item.primary)
        try realm.write { realm.add(item); realm.add(stored) }

        func cards() -> [ChatLinkPreview] {
            let presentation = SavedMessageDisplayPolicy.presentation(for: item, currentUserJid: item.owner)
            let snapshot = ChatMessageDisplaySnapshot(item: item, presentation: presentation)
            let text = snapshot.attributedBody(attributes: [.font: UIFont.systemFont(ofSize: 17)])
            return ChatLinkPreview.cards(in: .attributedText(text), references: snapshot.presentation.visibleReferences)
        }
        XCTAssertEqual(cards().first?.url.absoluteString, url)
        XCTAssertTrue(item.references.isEmpty)
        try realm.write { item.body = url + " edited" }
        XCTAssertTrue(cards().isEmpty)
    }

    func testProxyRequiredEvenForTrustedImages() async throws {
        let source = URL(string: url)!
        let proxy = URL(string: "https://proxy.example.net/service/")!
        let resolved = URL(string: "https://proxy.example.net/service/proxy/files/123/")!
        let router = PrivacyProxyMediaRouter(context: { _ in
            .init(policy: .always, localEnabled: true, premium: false, endpoint: proxy, trustedHosts: ["trail.example"])
        }, resolveExternal: { _, _ in resolved })
        let routed = try await router.resolveLinkPreviewImage(source, owner: "b@example.org")
        XCTAssertEqual(routed, resolved)
    }

    func testImagePolicyAndWebOffsetsAfterEmoji() throws {
        let extra = #"<meta property="og:image" content="https://image.example/photo.jpg"/>"#
        let body = "🎒 " + url + " end"
        let refs = try parse(body, reference(url, begin: 3, end: 3 + url.utf16.count, extra: extra))
        let snapshots = refs.map(ChatMessageReferenceSnapshot.init)
        let text = NSAttributedString(string: body)
        let cards = ChatLinkPreview.cards(in: .attributedText(text), references: snapshots)
        XCTAssertEqual(cards.first?.image?.host, "image.example")
        let disabled = ChatLinkPreview.cards(in: .attributedText(text), references: snapshots, allowImages: false)
        XCTAssertEqual(disabled.first?.title, "Ладожские шхеры")
        XCTAssertNil(disabled.first?.image)
    }
}

extension ChatLinkPreviewTests {
    @MainActor
    func testCardAppearanceInBothThemes() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 332, height: 900))
            window.overrideUserInterfaceStyle = style
            let canvas = UIView(frame: window.bounds)
            window.addSubview(canvas)
            window.isHidden = false
            defer { window.isHidden = true }
            canvas.backgroundColor = style == .light ? UIColor(red: 0.84, green: 1, blue: 0.73, alpha: 1) : .black
            var y: CGFloat = 10
            for (width, height) in [(1200, 630), (600, 800), (64, 64)] {
                let card = try XCTUnwrap(ChatLinkPreview(metadata: [
                    "url": url, "og:title": "Ладожские шхеры", "og:description": "Маршрут на два дня с остановками на островах",
                    "og:image": "https://image.example/cover", "og:image:width": String(width), "og:image:height": String(height)
                ]))
                let layout = ChatLinkPreviewLayout(card, width: 312, category: .large)
                let view = ChatLinkPreviewView(card: card, outgoing: height == 800, owner: nil)
                canvas.addSubview(view)
                view.frame = CGRect(x: 10, y: y, width: layout.width, height: layout.height)
                view.apply(layout)
                if card.image != nil {
                    let cover = try XCTUnwrap(view.subviews.compactMap { $0 as? UIImageView }.first)
                    cover.image = UIImage(named: "summer") ?? UIImage(systemName: "photo")
                    cover.contentMode = .scaleAspectFill
                }
                XCTAssertEqual(view.traitCollection.userInterfaceStyle, style)
                XCTAssertTrue(view.bounds.contains(layout.domainFrame))
                XCTAssertTrue(view.bounds.contains(layout.titleFrame))
                XCTAssertGreaterThan(layout.descriptionFrame.minY, layout.titleFrame.maxY)
                XCTAssertEqual(view.accessibilityTraits, .link)
                y = view.frame.maxY + 10
            }
            canvas.frame = CGRect(x: 0, y: 0, width: 332, height: y)
            canvas.layoutIfNeeded()
            canvas.traitCollection.performAsCurrent {
                let image = UIGraphicsImageRenderer(size: canvas.bounds.size).image { context in
                    canvas.layer.render(in: context.cgContext)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = style == .light ? "OGP-Light" : "OGP-Dark"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}

extension ChatLinkPreviewTests {
    private func illustrated(_ path: String, height: Int = 400) throws -> ChatLinkPreview {
        try XCTUnwrap(ChatLinkPreview(metadata: [
            "url": url, "og:title": "Ладожские шхеры", "og:description": "Поход на два дня",
            "og:image": "https://image.example/" + path, "og:image:width": "800", "og:image:height": String(height)
        ]))
    }

    @MainActor
    func testFailedCoverShrinksOnlyMatchingPreviewAndKeepsFooter() throws {
        let owner = "me@example.org", jid = "you@example.org", outgoing = false
        let text = NSAttributedString(string: url, attributes: [.font: UIFont.systemFont(ofSize: 17)])
        let card = try illustrated("banner")
        var item = ChatViewController.Datasource(
            primary: "archive-test", jid: jid, owner: owner, outgoing: outgoing, sender: Sender(id: jid, displayName: "A"),
            messageId: "archive-test", sentDate: Date(), editDate: nil, kind: .attributedText(text),
            withAuthor: false, withAvatar: false, error: false, errorType: "", canPinMessage: false,
            canEditMessage: false, canDeleteMessage: true, forwards: [], isOutgoing: outgoing, isEdited: false,
            groupchatAuthorRole: "", groupchatAuthorId: "", groupchatAuthorNickname: "", groupchatAuthorBadge: "",
            isHasAttachedMessages: false, isDownloaded: true, state: .deliver, searchString: nil, burnDate: -1,
            afterburnInterval: -1, archivedId: "200", queryIds: nil, isRead: true, images: [], videos: [],
            files: [], audios: [], timeMarkerText: NSAttributedString(string: "11:23"), indicator: .none, avatarUrl: nil, linkPreviews: [card])
        let context = ChatMessageLayoutContext(width: 390,
            contentSizeCategory: UIContentSizeCategory.large.rawValue, localeIdentifier: "ru_RU",
            interfaceStyleRawValue: UIUserInterfaceStyle.light.rawValue,
            messageStyle: "bubble", cornerRadius: "16", avatarMode: "bottom")
        let thumb = try illustrated("portrait", height: 1100)
        item.linkPreviews.append(thumb)
        let layout = ChatMessageLayoutCalculator.measure(item, context)
        let flow = MessagesCollectionViewFlowLayout()
        flow.previewImageFailed(primary: item.primary, card: card)
        let first = flow.previewLayout(layout, for: item)
        XCTAssertEqual(first.linkPreviewLayouts.map(\.style), [.text, .thumbnail])
        XCTAssertLessThan(first.cellSize.height, layout.cellSize.height)
        XCTAssertEqual(first.cellSize.height - first.messageContainerSize.height,
                       layout.cellSize.height - layout.messageContainerSize.height)
        XCTAssertEqual(first.timeMarkerSize, layout.timeMarkerSize)
        XCTAssertEqual(first, flow.previewLayout(layout, for: item))
        flow.previewImageFailed(primary: item.primary, card: thumb)
        let both = flow.previewLayout(layout, for: item)
        XCTAssertEqual(both.linkPreviewLayouts.map(\.style), [.text, .text])
        XCTAssertLessThan(both.linkPreviewLayouts[1].titleFrame.minX, first.linkPreviewLayouts[1].titleFrame.minX)
        item.linkPreviews[0] = try illustrated("new")
        let updated = ChatMessageLayoutCalculator.measure(item, context)
        XCTAssertEqual(flow.previewLayout(updated, for: item).linkPreviewLayouts.map(\.style), [.banner, .text])
        XCTAssertEqual(MessagesCollectionViewFlowLayout().previewLayout(updated, for: item), updated)
    }

    @MainActor
    func testFailedResolutionReportsOnceAndCancellationAllowsResume() async throws {
        let card = try illustrated("failure")
        var requests = 0
        let started = expectation(description: "First request started")
        let view = ChatLinkPreviewView(card: card, outgoing: false, owner: "me@example.org") { _, _ in
            requests += 1
            if requests == 1 {
                started.fulfill()
                try await Task.sleep(nanoseconds: 5_000_000_000)
            }
            throw URLError(.timedOut)
        }
        let failure = expectation(description: "Only the second request failed")
        var failures = 0
        view.onImageFailure = { failures += 1; failure.fulfill() }
        view.resume()
        await fulfillment(of: [started], timeout: 2)
        view.cancel()
        view.resume()
        await fulfillment(of: [failure], timeout: 2)
        view.resume()
        await Task.yield()
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(requests, 2)
        XCTAssertTrue(view.subviews.compactMap { $0 as? UIImageView }.allSatisfy(\.isHidden))
        XCTAssertTrue(view.accessibilityLabel?.contains(card.domain) == true)
    }
}
