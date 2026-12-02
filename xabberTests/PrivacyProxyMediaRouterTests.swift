import XCTest
@testable import xabber

final class PrivacyProxyMediaRouterTests: XCTestCase {
    private let owner = "alice@example.com"
    private let endpoint = URL(string: "https://proxy.example.net/service/")!
    private let external = URL(string: "https://files.example.org/photo.jpg?x=1&y=2")!
    private let resolved = URL(string: "https://proxy.example.net/service/proxy/files/123/")!

    func testAbsentProxyLoadsMediaDirectlyWithoutConsent() async throws {
        for policy in [CommonConfigManager.PrivacyProxyPolicy.never, .manual, .always, .payed] {
            let router = PrivacyProxyMediaRouter(context: { _ in
                .init(policy: policy, localEnabled: true, premium: true, endpoint: nil,
                      trustedHosts: [], proxyNotAdvertised: true)
            }, resolveExternal: { _, _ in
                XCTFail("An unadvertised proxy must not be contacted")
                throw URLError(.unsupportedURL)
            })
            XCTAssertFalse(router.imageRequiresConsent(external, owner: owner))
            XCTAssertFalse(router.canRequestDirectImage(external, owner: owner))
            XCTAssertFalse(router.restrictsRedirects(owner: owner))
            let image = try await router.resolveImage(external, owner: owner)
            let automatic = try await router.resolveAutomaticImage(external, owner: owner)
            let sticker = try await router.resolveSticker(external, owner: owner)
            let media = try await router.resolve(external, owner: owner)
            XCTAssertEqual(image, external)
            XCTAssertEqual(automatic, external)
            XCTAssertEqual(sticker, external)
            XCTAssertEqual(media, external)
        }
    }

    func testDisabledProxyLoadsAllMediaWithoutConsent() async throws {
        for policy in [CommonConfigManager.PrivacyProxyPolicy.manual, .payed, .never] {
            let router = makeRouter(policy: policy, enabled: false) { _, _ in
                XCTFail("A disabled proxy must not be contacted")
                throw URLError(.unsupportedURL)
            }
            XCTAssertFalse(router.imageRequiresConsent(external, owner: owner))
            XCTAssertFalse(router.canRequestDirectImage(external, owner: owner))
            XCTAssertFalse(router.restrictsRedirects(owner: owner))
            let image = try await router.resolveImage(external, owner: owner)
            let automatic = try await router.resolveAutomaticImage(external, owner: owner)
            let sticker = try await router.resolveSticker(external, owner: owner)
            let file = try await router.resolve(external, owner: owner)
            XCTAssertEqual(image, external)
            XCTAssertEqual(automatic, external)
            XCTAssertEqual(sticker, external)
            XCTAssertEqual(file, external)
        }
    }

    func testConsentForFailedEnabledProxyIsScopedAndBackgroundCannotUseIt() async throws {
        let router = makeRouter(policy: .manual, enabled: true) { _, _ in
            throw URLError(.cannotConnectToHost)
        }
        do {
            _ = try await router.resolveImage(external, owner: owner)
            XCTFail("A failed proxy must wait for consent")
        } catch PrivacyProxyMediaRouter.RoutingError.imageConsentRequired {}
        XCTAssertTrue(router.grantDirectImage(external, owner: owner))
        let approved = try await router.resolveImage(external, owner: owner)
        XCTAssertEqual(approved, external)
        XCTAssertTrue(router.canRequestDirectImage(external, owner: "bob@example.com"))
        XCTAssertTrue(router.canRequestDirectImage(external.appendingPathComponent("other"), owner: owner))
        do {
            _ = try await router.resolveAutomaticImage(external, owner: owner)
            XCTFail("Background work must not use a foreground grant")
        } catch PrivacyProxyMediaRouter.RoutingError.imageConsentRequired {}
        router.clearImageConsent(owner: owner)
        XCTAssertTrue(router.canRequestDirectImage(external, owner: owner))
    }

    func testOptionalProxyCanFallBackOnlyAfterApprovalAndAlwaysCannot() async throws {
        let optional = makeRouter(policy: .manual, enabled: true) { _, _ in
            throw URLError(.cannotConnectToHost)
        }
        do {
            _ = try await optional.resolveImage(external, owner: owner)
            XCTFail("A failed proxy must not authorize direct loading")
        } catch PrivacyProxyMediaRouter.RoutingError.imageConsentRequired {}
        XCTAssertTrue(optional.grantDirectImage(external, owner: owner))
        let approved = try await optional.resolveImage(external, owner: owner)
        XCTAssertEqual(approved, external)

        let mandatory = makeRouter(policy: .always, enabled: true, advertised: false) { _, _ in
            XCTFail("No endpoint to use")
            return self.resolved
        }
        XCTAssertFalse(mandatory.canRequestDirectImage(external, owner: owner))
        XCTAssertFalse(mandatory.grantDirectImage(external, owner: owner))
        do {
            _ = try await mandatory.resolveImage(external, owner: owner)
            XCTFail("Always requires proxy for an external image")
        } catch PrivacyProxyMediaRouter.RoutingError.unavailable {}
    }

    func testAutomaticImageUsesProxyOrTrustedHostWithoutConsent() async throws {
        let router = makeRouter(policy: .manual, enabled: true) { url, owner in
            XCTAssertEqual(url, self.external)
            XCTAssertEqual(owner, self.owner)
            return self.resolved
        }
        let proxied = try await router.resolveImage(external, owner: owner)
        XCTAssertEqual(proxied, resolved)
        let trusted = URL(string: "https://gallery.example.net/photo.jpg")!
        let direct = try await router.resolveAutomaticImage(trusted, owner: owner)
        XCTAssertEqual(direct, trusted)
    }

    func testStickerAndPhotoLoadDirectlyWithProxyOff() async throws {
        let sticker = try XCTUnwrap(URL(string: "https://stickers.example.org/party.webp"))
        let router = makeRouter(policy: .manual, enabled: false) { _, _ in
            XCTFail("A disabled proxy must not receive the sticker URL")
            return self.resolved
        }

        let routed = try await router.resolveSticker(sticker, owner: owner)

        XCTAssertEqual(routed, sticker)
        let image = try await router.resolveImage(sticker, owner: owner)
        XCTAssertEqual(image, sticker)
    }

    func testStickerUsesEnabledProxyEvenForTrustedSourcesAndApprovedPhotos() async throws {
        let trusted = try XCTUnwrap(URL(string: "https://gallery.example.net/party.webp"))
        let own = try XCTUnwrap(URL(string: "https://media.example.com/party.webp"))
        for source in [external, trusted, own] {
            let router = makeRouter(policy: .manual, enabled: true) { url, owner in
                XCTAssertEqual(url, source)
                XCTAssertEqual(owner, self.owner)
                return self.resolved
            }
            if source == external {
                XCTAssertTrue(router.grantDirectImage(source, owner: owner))
            }

            let routed = try await router.resolveSticker(source, owner: owner)

            XCTAssertEqual(routed, resolved)
        }
    }

    func testStickerDoesNotFallBackAfterProxyFailureEvenWithPhotoConsent() async throws {
        let router = makeRouter(policy: .manual, enabled: true) { _, _ in
            throw URLError(.cannotConnectToHost)
        }
        XCTAssertTrue(router.grantDirectImage(external, owner: owner))

        do {
            _ = try await router.resolveSticker(external, owner: owner)
            XCTFail("A failed sticker proxy must not fall back to an approved photo's direct URL")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cannotConnectToHost)
        }
    }

    func testStickerFailsWhenActiveProxyHasNoEndpoint() async throws {
        for policy in [CommonConfigManager.PrivacyProxyPolicy.manual, .always] {
            let router = makeRouter(policy: policy, enabled: true, advertised: false) { _, _ in
                XCTFail("A proxy without an endpoint cannot receive a sticker request")
                return self.resolved
            }

            do {
                _ = try await router.resolveSticker(external, owner: owner)
                XCTFail("An active proxy without an endpoint must not use the direct sticker URL")
            } catch PrivacyProxyMediaRouter.RoutingError.unavailable {}
        }
    }

    func testStickerRejectsProxyLookupThatReturnsTheOriginalURL() async throws {
        let trusted = try XCTUnwrap(URL(string: "https://gallery.example.net/party.webp"))
        let router = makeRouter(policy: .always, enabled: false) { _, _ in trusted }

        do {
            _ = try await router.resolveSticker(trusted, owner: owner)
            XCTFail("A proxy lookup must return a URL on the configured proxy")
        } catch PrivacyProxyMediaRouter.RoutingError.invalidDownloadResponse {}
    }

    func testStickerRejectsUnsupportedSourcesWhenProxyIsOff() async throws {
        let router = makeRouter(policy: .manual, enabled: false) { _, _ in
            XCTFail("An invalid sticker source must not reach the proxy")
            return self.resolved
        }
        for rawURL in ["ftp://stickers.example.org/party.webp", "https://user:password@stickers.example.org/party.webp"] {
            let source = try XCTUnwrap(URL(string: rawURL))
            do {
                _ = try await router.resolveSticker(source, owner: owner)
                XCTFail("Remote sticker URLs require HTTP(S) without credentials")
            } catch PrivacyProxyMediaRouter.RoutingError.invalidSource {}
        }
    }

    func testManualOffAndNeverKeepExistingURLs() async throws {
        for policy in [CommonConfigManager.PrivacyProxyPolicy.manual, .never] {
            let router = makeRouter(policy: policy, enabled: false) { _, _ in
                XCTFail("Disabled proxy must not resolve the URL")
                return self.resolved
            }
            let url = try await router.resolve(external, owner: owner)
            XCTAssertEqual(url, external)
        }
    }

    func testMandatoryProxyRoutesExternalButKeepsLocalAndOwnGallery() async throws {
        let router = makeRouter(policy: .always, enabled: false) { url, owner in
            XCTAssertEqual(url, self.external)
            XCTAssertEqual(owner, self.owner)
            return self.resolved
        }
        let proxied = try await router.resolve(external, owner: owner)
        XCTAssertEqual(proxied, resolved)
        for rawURL in ["data:image/png;base64,AAAA", "file:///tmp/a", "https://media.example.com/a",
                       "https://gallery.example.net/a"] {
            let url = try XCTUnwrap(URL(string: rawURL))
            let result = try await router.resolve(url, owner: owner)
            XCTAssertEqual(result, url)
        }
    }

    func testMissingProxyAndLookupFailureDoNotReturnExternalURL() async {
        let missing = makeRouter(policy: .always, enabled: false, advertised: false) { _, _ in
            XCTFail("There is no endpoint")
            return self.resolved
        }
        let failed = makeRouter(policy: .manual, enabled: true) { _, _ in
            throw URLError(.cannotConnectToHost)
        }
        for router in [missing, failed] {
            do {
                _ = try await router.resolve(external, owner: owner)
                XCTFail("An external source requires a successful proxy lookup")
            } catch {}
        }
    }

    func testPaidPreferenceRequiresCurrentEntitlement() async throws {
        let router = makeRouter(policy: .payed, enabled: true, premium: false) { _, _ in
            XCTFail("The account has no active Premium")
            return self.resolved
        }
        let url = try await router.resolve(external, owner: owner)
        XCTAssertEqual(url, external)
    }

    func testRedirectsKeepOriginAndNeverDowngradeTLS() {
        let origin = URL(string: "https://proxy.example.net/file")!
        XCTAssertTrue(PrivacyProxyMediaRouter.allowsRedirect(from: origin, to: URL(string: "https://proxy.example.net/other")!))
        XCTAssertFalse(PrivacyProxyMediaRouter.allowsRedirect(from: origin, to: URL(string: "https://proxy.example.net.evil/other")!))
        XCTAssertFalse(PrivacyProxyMediaRouter.allowsRedirect(from: origin, to: URL(string: "http://proxy.example.net/other")!))
        XCTAssertFalse(PrivacyProxyMediaRouter.allowsRedirect(from: origin, to: URL(string: "https://proxy.example.net:8080/other")!))
    }

    func testNotificationRoutesDirectlyOnlyForAccountWithoutAdvertisedProxy() throws {
        let suite = "PrivacyProxyAbsent.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PrivacyProxyPushRouting(defaults: defaults)
        store.publish(endpoint: nil, trustedHosts: [], owner: owner, proxyNotAdvertised: true)

        XCTAssertFalse(store.needsProxy(owner: owner, policy: .always))
        XCTAssertEqual(store.routeImage(external, owner: owner, policy: .always), external)
        XCTAssertTrue(store.needsProxy(owner: "bob@example.com", policy: .always))
        XCTAssertNil(store.routeImage(external, owner: "bob@example.com", policy: .always))

        store.publish(endpoint: endpoint, trustedHosts: [], owner: owner)
        XCTAssertTrue(store.needsProxy(owner: owner, policy: .always))
        XCTAssertNil(store.routeImage(external, owner: owner, policy: .always))
    }

    func testNotificationUsesOnlyMatchingShortLivedProxyMapping() throws {
        let suite = "PrivacyProxyMediaRouterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PrivacyProxyPushRouting(defaults: defaults)
        let now = Date()

        store.publish(endpoint: endpoint, trustedHosts: ["gallery.example.net"], owner: owner)
        store.remember(source: external, resolved: resolved, endpoint: endpoint, owner: owner, now: now)
        XCTAssertEqual(store.route(external, owner: owner, now: now), resolved)
        XCTAssertNil(store.route(external, owner: "bob@example.com", now: now))
        XCTAssertNil(store.route(external, owner: owner, now: now.addingTimeInterval(601)))
        XCTAssertNil(store.route(external, owner: owner, requiresPremium: true, now: now))
        store.publishPremiumExpiration(now.addingTimeInterval(20), owner: owner)
        XCTAssertEqual(store.route(external, owner: owner, requiresPremium: true, now: now), resolved)
        XCTAssertNil(store.route(external, owner: owner, requiresPremium: true, now: now.addingTimeInterval(21)))
        store.publish(endpoint: URL(string: "https://new-proxy.example.net/")!, trustedHosts: [], owner: owner)
        XCTAssertNil(store.route(external, owner: owner, now: now))
    }

    func testStickerUsesCachedProxyURLForTrustedHost() async throws {
        let suite = "StickerProxyRouting.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PrivacyProxyPushRouting(defaults: defaults)
        let gallery = URL(string: "https://gallery.example.net/sticker.webp")!
        store.publish(endpoint: endpoint, trustedHosts: ["gallery.example.net"], owner: owner)
        store.remember(source: gallery, resolved: resolved, endpoint: endpoint, owner: owner)
        let router = makeRouter(policy: .manual, enabled: true, pushRouting: store) { _, _ in
            XCTFail("A cached proxy route should be reused")
            return self.resolved
        }

        let sticker = try await router.resolveSticker(gallery, owner: owner)
        let photo = try await router.resolveImage(gallery, owner: owner)

        XCTAssertEqual(sticker, resolved)
        XCTAssertEqual(photo, gallery)
    }

    private func makeRouter(
        policy: CommonConfigManager.PrivacyProxyPolicy,
        enabled: Bool,
        premium: Bool = false,
        advertised: Bool = true,
        pushRouting: PrivacyProxyPushRouting? = nil,
        resolve: @escaping (URL, String) async throws -> URL
    ) -> PrivacyProxyMediaRouter {
        PrivacyProxyMediaRouter(context: { _ in
            .init(
                policy: policy,
                localEnabled: enabled,
                premium: premium,
                endpoint: advertised ? self.endpoint : nil,
                trustedHosts: ["gallery.example.net"]
            )
        }, resolveExternal: resolve, pushRouting: pushRouting)
    }
}
