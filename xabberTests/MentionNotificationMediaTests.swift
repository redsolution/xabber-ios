import XCTest
import RealmSwift
@testable import xabber

@MainActor
final class MentionNotificationMediaTests: XCTestCase {
    private let owner = "viewer@example.test"

    private func reference(_ type: String, _ id: String, thumbnail: String? = nil) -> MessageReferenceStorageItem {
        let ref = MessageReferenceStorageItem()
        ref.primary = id
        ref.owner = owner
        ref.kind = .media
        ref.url = "https://example.test/\(id)"
        ref.metadata = ["media-type": type]
        if let thumbnail { ref.metadata?["thumbnail-uri"] = thumbnail }
        return ref
    }

    func testOnlyPermittedPhotoAndVideoPosterAreRequested() {
        let message = MessageStorageItem()
        message.owner = owner
        message.body = "Caption"
        let secret = reference("image/jpeg", "secret")
        secret.isSensitive = true
        let hidden = reference("image/jpeg", "hidden")
        hidden.isLocallyHiddenByReport = true
        let foreign = reference("image/jpeg", "foreign")
        foreign.owner = "other@example.test"
        let poster = "https://example.test/poster"
        message.references.append(objectsIn: [reference("image/jpeg", "photo"), secret, hidden, foreign,
            reference("video/mp4", "video", thumbnail: poster), reference("video/mp4", "no-frame"),
            reference("application/pdf", "file"), reference("image/jpeg", "unsafe", thumbnail: "file:///etc/passwd")])
        let items = MentionCardMedia.items(in: message)
        XCTAssertEqual(items.map(\.url.lastPathComponent), ["photo", "poster", "unsafe"])
        XCTAssertTrue(items.allSatisfy { $0.owner == owner })
        message.isDeleted = true
        XCTAssertTrue(MentionCardMedia.items(in: message).isEmpty)
    }

    func testAlbumExpansionAndCancellationDiscardLateResponses() throws {
        let source = MessageStorageItem()
        source.owner = owner
        for n in 1...5 { source.references.append(reference("image/png", "photo-\(n)")) }
        let items = MentionCardMedia.items(in: source)
        let loader = Stub()
        let strip = MentionMediaStrip()
        strip.pipeline = loader
        strip.show(items, expanded: false)
        XCTAssertEqual(loader.requests.count, 3)
        XCTAssertTrue(loader.requests.allSatisfy { !$0.allowsImageConsent && $0.owner == owner })
        let first = try XCTUnwrap(loader.callbacks.first)
        first(.failure(.loadFailed))
        strip.show(items, expanded: true)
        XCTAssertEqual(strip.imageViews.count, 5)
        XCTAssertEqual(loader.cancelled, 3)
        first(.success(.init(image: UIImage(), pixelSize: .init(width: 48, height: 48), source: .loader)))
        XCTAssertTrue(strip.imageViews.allSatisfy { $0.image == nil })
        strip.show([], expanded: false)
        XCTAssertTrue(strip.isHidden)
        XCTAssertEqual(loader.cancelled, 8)
    }

    func testVisibleSourceLoadsOnlyAfterMatchingHistoryAndInvalidatesOnReport() throws {
        let saved = Realm.Configuration.defaultConfiguration
        Realm.Configuration.defaultConfiguration = .init(inMemoryIdentifier: UUID().uuidString)
        defer { Realm.Configuration.defaultConfiguration = saved }
        let realm = try WRealm.safe()
        let item = NotificationStorageItem()
        item.primary = "xen"
        item.owner = owner
        item.jid = "room@example.test"
        item.sourceChatJid = item.jid
        item.sourceArchivedId = "target"
        item.shouldShow = true
        item.category = .mention
        try realm.write { realm.add(item) }
        let source = try XCTUnwrap(MentionCardSource(item, in: realm))
        let missing = expectation(description: "No local original")
        let loaded = expectation(description: "Original received")
        let hidden = expectation(description: "Original hidden")
        let observer = MentionCardDetails.observe(source) { details, changed in
            if !changed {
                XCTAssertNil(details)
                missing.fulfill()
            } else if let details {
                XCTAssertEqual(details.media.map(\.reference), ["photo"])
                loaded.fulfill()
            } else {
                hidden.fulfill()
            }
        }
        defer { observer?.invalidate() }
        wait(for: [missing], timeout: 2)
        let message = MessageStorageItem()
        message.primary = "group"
        message.owner = owner
        message.conversationType = .group
        message.opponent = item.jid
        message.archivedId = "target"
        message.references.append(reference("image/jpeg", "photo"))
        try realm.write { realm.add(message) }
        wait(for: [loaded], timeout: 2)
        try realm.write { message.isLocallyHiddenByReport = true }
        wait(for: [hidden], timeout: 2)
    }

    private final class Stub: ChatThumbnailServing {
        final class Subscription: ChatThumbnailSubscription {
            let onCancel: () -> Void
            init(_ onCancel: @escaping () -> Void) { self.onCancel = onCancel }
            func cancel() { onCancel() }
        }
        var requests = [ChatThumbnailRequest]()
        var cancelled = 0
        var callbacks = [(Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void]()
        func acquire(_ request: ChatThumbnailRequest, consumer: ChatThumbnailConsumer,
                     completion: ((Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void)?) -> ChatThumbnailSubscription {
            requests.append(request)
            if let completion { callbacks.append(completion) }
            return Subscription { [weak self] in self?.cancelled += 1 }
        }
    }
}
