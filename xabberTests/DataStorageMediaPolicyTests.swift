import XCTest
import UIKit
@testable import xabber

final class DataStorageMediaPolicyTests: XCTestCase {
    func testPhotosRespectChatPreferenceButPreserveOutgoingAndLocalPreviews() {
        XCTAssertFalse(DataStorageMediaPolicy.automaticallyLoadPhotos(enabled: false, outgoing: false, local: false))
        XCTAssertTrue(DataStorageMediaPolicy.automaticallyLoadPhotos(enabled: true, outgoing: false, local: false))
        XCTAssertTrue(DataStorageMediaPolicy.automaticallyLoadPhotos(enabled: false, outgoing: true, local: false))
        XCTAssertTrue(DataStorageMediaPolicy.automaticallyLoadPhotos(enabled: false, outgoing: false, local: true))
    }

    func testAutomaticFileRoutingRejectsUntrustedHostsWithoutProxy() async throws {
        let router = PrivacyProxyMediaRouter(context: { _ in
            .init(policy: .manual, localEnabled: false, premium: false, endpoint: nil, trustedHosts: ["trusted.example"])
        }, resolveExternal: { _, _ in XCTFail("Proxy should not be called"); throw URLError(.cannotConnectToHost) })
        let trusted = try XCTUnwrap(URL(string: "https://trusted.example/file"))
        let external = try XCTUnwrap(URL(string: "https://third-party.example/file"))
        let resolved = try await router.resolveAutomaticFile(trusted, owner: "owner@example.test")
        XCTAssertEqual(resolved, trusted)
        do {
            _ = try await router.resolveAutomaticFile(external, owner: "owner@example.test")
            XCTFail("An untrusted host must not receive a background request")
        } catch { }
    }

    func testAutomaticFileRoutingUsesProxyForExternalHosts() async throws {
        let endpoint = try XCTUnwrap(URL(string: "https://proxy.example/"))
        let proxied = try XCTUnwrap(URL(string: "https://proxy.example/proxy/files/123"))
        let router = PrivacyProxyMediaRouter(context: { _ in
            .init(policy: .manual, localEnabled: true, premium: false, endpoint: endpoint, trustedHosts: [])
        }, resolveExternal: { _, _ in proxied })
        let external = try XCTUnwrap(URL(string: "https://third-party.example/file"))
        let resolved = try await router.resolveAutomaticFile(external, owner: "owner@example.test")
        XCTAssertEqual(resolved, proxied)
    }

    func testPreloadRequiresAnAuthenticatedFileWithKnownSizeWithinTheLimit() {
        XCTAssertFalse(DataStorageMediaPolicy.shouldPreload(encrypted: false, bytes: 42, limitMB: 10))
        XCTAssertFalse(DataStorageMediaPolicy.shouldPreload(encrypted: true, bytes: nil, limitMB: 10))
        XCTAssertFalse(DataStorageMediaPolicy.shouldPreload(encrypted: true, bytes: 1, limitMB: 0))
        XCTAssertTrue(DataStorageMediaPolicy.shouldPreload(encrypted: true, bytes: 10 * 1_048_576, limitMB: 10))
        XCTAssertFalse(DataStorageMediaPolicy.shouldPreload(encrypted: true, bytes: 10 * 1_048_576 + 1, limitMB: 10))
        XCTAssertTrue(DataStorageMediaPolicy.shouldPreload(encrypted: true, bytes: 20 * 1_048_576, limitMB: DataStoragePreferences.anySizeMegabytes))
    }
    func testChangingSharedPhotoPolicyNotifiesActiveChats() {
        let preferences = DataStoragePreferences.shared
        let previous = preferences.photos(.group)
        defer { preferences.setPhotos(previous, for: .group) }
        let changed = expectation(forNotification: .dataStorageDownloadPolicyDidChange, object: nil)
        preferences.setPhotos(!previous, for: .group)
        wait(for: [changed], timeout: 1)
    }

    @MainActor
    func testDisabledPhotoKeepsEmbeddedPreviewWhileWaitingForManualDownload() throws {
        let pipeline = TestThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = pipeline
        grid.allowsAutomaticPhotos = false
        let remote = try XCTUnwrap(URL(string: "https://example.test/photo.jpg"))
        let preview = try XCTUnwrap(URL(string: "data:image/png;base64,AA=="))
        grid.configure([ImageAttachment(primary: "photo", url: remote, previewUrl: preview, size: CGSize(width: 100, height: 100))], representedBy: "message")
        let image = UIImage()
        pipeline.completions[0](.success(.init(image: image, pixelSize: .init(width: 4, height: 4), source: .loader)))
        XCTAssertEqual(pipeline.requests.count, 2)
        XCTAssertTrue(pipeline.requests[1].cacheOnly)
        pipeline.completions[1](.failure(.loadFailed))
        XCTAssertTrue(grid.views.first?.image === image)
        XCTAssertEqual(grid.views.first?.thumbnailPresentationState, .awaitingDownload)
    }

    @MainActor
    func testDisabledPhotoUsesCacheOnlyAndTapStartsDownload() throws {
        let pipeline = TestThumbnailServing()
        let grid = InlineImagesGridView(frame: CGRect(x: 0, y: 0, width: 220, height: 220))
        grid.thumbnailPipeline = pipeline
        grid.allowsAutomaticPhotos = false
        let url = try XCTUnwrap(URL(string: "https://example.test/photo.jpg"))
        grid.configure([ImageAttachment(primary: "photo", url: url, size: CGSize(width: 100, height: 100))], representedBy: "message")
        XCTAssertEqual(pipeline.requests.count, 1)
        XCTAssertTrue(try XCTUnwrap(pipeline.requests.first).cacheOnly)
        pipeline.completions[0](.failure(.loadFailed))
        XCTAssertEqual(grid.views.first?.thumbnailPresentationState, .awaitingDownload)
        XCTAssertTrue(grid.handleTouch(at: CGPoint(x: 100, y: 100), callback: nil))
        XCTAssertEqual(pipeline.requests.count, 2)
        XCTAssertFalse(try XCTUnwrap(pipeline.requests.last).cacheOnly)
    }

}


private final class TestThumbnailSubscription: ChatThumbnailSubscription { func cancel() {} }
private final class TestThumbnailServing: ChatThumbnailServing {
    var requests: [ChatThumbnailRequest] = []
    var completions: [(Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void] = []
    func acquire(_ request: ChatThumbnailRequest, consumer: ChatThumbnailConsumer, completion: ((Result<ChatThumbnailDelivery, ChatThumbnailPipelineError>) -> Void)?) -> ChatThumbnailSubscription {
        requests.append(request)
        if let completion { completions.append(completion) }
        return TestThumbnailSubscription()
    }
}
