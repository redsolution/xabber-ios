import XCTest
import SwiftKeychainWrapper
@testable import xabber

final class HostedCredentialIsolationTests: XCTestCase {
    func testAppAndPushExtensionConfigureStorageGroupsForTheSelectedHost() throws {
        let host = try XCTUnwrap(Bundle.main.bundleIdentifier)
        let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let push = try XCTUnwrap(Bundle(url: plugins.appendingPathComponent("xabber-push-extension.appex")))
        XCTAssertEqual(push.bundleIdentifier, host + StorageIdentity.extensionSuffix)
        let group = CredentialsManager.uniqueKeychainAccessGroup()
        let prefix = try XCTUnwrap(group.split(separator: ".").first)
        XCTAssertEqual(group, "\(prefix).\(host)")
        for bundle in [Bundle.main, push] {
            XCTAssertEqual(bundle.object(forInfoDictionaryKey: CredentialsManager.keychainAccessGroupInfoKey) as? String, group)
            XCTAssertEqual(bundle.object(forInfoDictionaryKey: "XabberApplicationGroup") as? String, "group." + host)
        }
        if case .testHost = StorageIdentity.current {
            let appGroup = CredentialsManager.uniqueAccessGroup()
            XCTAssertEqual(appGroup, "group." + host)
            XCTAssertNotNil(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup))
            let extensionIdentity = try XCTUnwrap(StorageIdentity(bundleIdentifier: push.bundleIdentifier, isExtension: true))
            let extensionStore = CredentialsManager.resolvedCredentialsStore(
                base: bundledStore, identity: extensionIdentity, environment: [:], arguments: []
            )
            XCTAssertEqual(extensionStore.uniqueAccessGroup, appGroup)
        }
    }

    func testDedicatedHostColdLaunchNeverSelectsApplicationCredentials() throws {
        try XCTSkipUnless(Bundle.main.bundleIdentifier == "xabber.ios.codex-hosted-tests")
        let coldLaunch = CredentialsManager.resolvedCredentialsStore(
            base: bundledStore, environment: [:], arguments: []
        )
        XCTAssertNotEqual(coldLaunch.uniqueServiceName, bundledStore.uniqueServiceName)
        XCTAssertNotEqual(coldLaunch.uniqueAccessGroup, bundledStore.uniqueAccessGroup)
        XCTAssertFalse(AppLaunchEnvironmentPolicy.shouldAutoconnectAccounts(isPushKit: false, environment: [:]))
        XCTAssertNotNil(AppLaunchEnvironmentPolicy.isolatedStorageDescriptor(environment: [:]))
    }

    func testSearchMockFixtureUsesIsolatedPreferencesAndKeychainService() {
        let environment = ["XABBER_SEARCH_MOCK_UI_TEST": "1", "XABBER_CHAT_PERFORMANCE_UI_TEST": "1"]
        let isolated = CredentialsManager.resolvedCredentialsStore(base: bundledStore, identity: .application, environment: environment,
            arguments: ["--xabber-chat-performance-fixture", "small"], processIdentifier: 101)
        XCTAssertNotEqual(isolated.uniqueAccessGroup, bundledStore.uniqueAccessGroup)
        XCTAssertNotEqual(isolated.uniqueServiceName, bundledStore.uniqueServiceName)
        let withoutFixture = CredentialsManager.resolvedCredentialsStore(base: bundledStore, identity: .application, environment: environment,
            arguments: [], processIdentifier: 101)
        XCTAssertEqual(withoutFixture.uniqueAccessGroup, bundledStore.uniqueAccessGroup)
    }
    func testKeychainAccessGroupUsesProcessedInfoValueInsteadOfApplicationGroup() {
        let resolved = CredentialsManager.resolvedKeychainAccessGroup(
            infoDictionary: [
                CredentialsManager.keychainAccessGroupInfoKey: "C423LXVKU5.xabber.ios"
            ],
            legacyAccessGroup: "group.xabber.ios"
        )

        XCTAssertEqual(resolved, "C423LXVKU5.xabber.ios")
        XCTAssertNotEqual(resolved, "group.xabber.ios")
    }

    func testKeychainAccessGroupFallsBackForMissingOrUnexpandedInfoValue() {
        for infoDictionary: [String: Any] in [
            [:],
            [CredentialsManager.keychainAccessGroupInfoKey: ""],
            [CredentialsManager.keychainAccessGroupInfoKey: "$(AppIdentifierPrefix)xabber.ios"]
        ] {
            XCTAssertEqual(
                CredentialsManager.resolvedKeychainAccessGroup(
                    infoDictionary: infoDictionary,
                    legacyAccessGroup: "group.xabber.ios"
                ),
                "group.xabber.ios"
            )
        }
    }

    func testBuiltApplicationContainsResolvedKeychainAccessGroup() {
        let configured = Bundle.main.object(
            forInfoDictionaryKey: CredentialsManager.keychainAccessGroupInfoKey
        ) as? String

        XCTAssertNotNil(configured)
        XCTAssertFalse(configured?.contains("$(") ?? true)
        XCTAssertEqual(CredentialsManager.uniqueKeychainAccessGroup(), configured)
        XCTAssertNotEqual(
            CredentialsManager.uniqueKeychainAccessGroup(),
            CredentialsManager.uniqueAccessGroup()
        )
    }

    func testBuiltApplicationCanRoundTripValueInAuthorizedKeychainGroup() {
        let keychain = KeychainWrapper(
            serviceName: CredentialsManager.uniqueServiceName(),
            accessGroup: CredentialsManager.uniqueKeychainAccessGroup()
        )
        let key = "hosted-keychain-probe-\(UUID().uuidString)"

        defer {
            _ = keychain.removeObject(forKey: key)
        }

        XCTAssertTrue(
            keychain.set(
                "probe",
                forKey: key,
                withAccessibility: .alwaysThisDeviceOnly
            )
        )
        XCTAssertEqual(keychain.string(forKey: key), "probe")
    }

    func testNormalApplicationLaunchKeepsBundledCredentialNamespace() {
        let base = bundledStore

        let resolved = CredentialsManager.resolvedCredentialsStore(
            base: base, identity: .application,
            environment: [:],
            processIdentifier: 101
        )

        XCTAssertEqual(resolved.uniqueServiceName, base.uniqueServiceName)
        XCTAssertEqual(resolved.uniqueAccessGroup, base.uniqueAccessGroup)
    }

    func testCustomIsolationFlagsWithoutHostedMarkerCannotChangeCredentialNamespace() {
        let base = bundledStore
        let environment = [
            AppLaunchEnvironmentPolicy.disableAccountAutoconnectEnvironmentKey: "1",
            AppLaunchEnvironmentPolicy.isolatedStorageEnvironmentKey: "1"
        ]

        let resolved = CredentialsManager.resolvedCredentialsStore(
            base: base, identity: .application,
            environment: environment,
            processIdentifier: 101
        )

        XCTAssertEqual(resolved.uniqueServiceName, base.uniqueServiceName)
        XCTAssertEqual(resolved.uniqueAccessGroup, base.uniqueAccessGroup)
    }

    func testIncompleteHostedOptInCannotChangeCredentialNamespace() {
        let base = bundledStore
        let environment = [
            AppLaunchEnvironmentPolicy.hostedXCTestEnvironmentKey: "/tmp/test.xctestconfiguration",
            AppLaunchEnvironmentPolicy.disableAccountAutoconnectEnvironmentKey: "1"
        ]

        let resolved = CredentialsManager.resolvedCredentialsStore(
            base: base, identity: .application,
            environment: environment,
            processIdentifier: 101
        )

        XCTAssertEqual(resolved.uniqueServiceName, base.uniqueServiceName)
        XCTAssertEqual(resolved.uniqueAccessGroup, base.uniqueAccessGroup)
    }

    func testExactIsolatedHostedXCTestUsesDistinctServiceWithinAuthorizedAccessGroup() {
        let base = bundledStore

        let resolved = CredentialsManager.resolvedCredentialsStore(
            base: base, identity: .application,
            environment: hostedUnitTestEnvironment,
            processIdentifier: 101
        )

        XCTAssertEqual(
            resolved.uniqueServiceName,
            base.uniqueServiceName + CredentialsManager.hostedXCTestServiceSuffix
        )
        XCTAssertNotEqual(resolved.uniqueServiceName, base.uniqueServiceName)
        XCTAssertNotEqual(resolved.uniqueAccessGroup, base.uniqueAccessGroup)
    }

    func testHostedCredentialNamespaceIsStableAcrossTestHostProcesses() {
        let base = bundledStore

        let first = CredentialsManager.resolvedCredentialsStore(
            base: base, identity: .application,
            environment: hostedUnitTestEnvironment,
            processIdentifier: 101
        )
        let second = CredentialsManager.resolvedCredentialsStore(
            base: base, identity: .application,
            environment: hostedUnitTestEnvironment,
            processIdentifier: 102
        )

        XCTAssertEqual(first.uniqueServiceName, second.uniqueServiceName)
        XCTAssertEqual(first.uniqueAccessGroup, second.uniqueAccessGroup)
    }

    func testRunningHostedProcessCannotAddressBundledProductionService() {
        let environment = ProcessInfo.processInfo.environment

        XCTAssertNotNil(environment[AppLaunchEnvironmentPolicy.hostedXCTestEnvironmentKey])
        XCTAssertEqual(
            environment[AppLaunchEnvironmentPolicy.disableAccountAutoconnectEnvironmentKey],
            "1"
        )
        XCTAssertEqual(
            environment[AppLaunchEnvironmentPolicy.isolatedStorageEnvironmentKey],
            "1"
        )
        XCTAssertEqual(
            CredentialsManager.uniqueServiceName(),
            bundledStore.uniqueServiceName + StorageIdentity.current.testServiceSuffix
        )
        XCTAssertNotEqual(CredentialsManager.uniqueServiceName(), bundledStore.uniqueServiceName)
        XCTAssertNotEqual(CredentialsManager.uniqueAccessGroup(), bundledStore.uniqueAccessGroup)
    }

    func testTestAppAndExtensionAreIsolatedWithEveryCombinationOfLaunchFlags() throws {
        for host in ["xabber.ios.codex-hosted-tests", "org.example.custom-qa"] {
            let app = try XCTUnwrap(StorageIdentity(bundleIdentifier: host, isExtension: false))
            let service = try XCTUnwrap(StorageIdentity(
                bundleIdentifier: host + ".xabber-push-extension", isExtension: true
            ))
            XCTAssertEqual(app, service)
            let expected = CredentialsManager.resolvedCredentialsStore(base: bundledStore, identity: app, environment: [:])
            XCTAssertNotEqual(expected.uniqueServiceName, bundledStore.uniqueServiceName)
            XCTAssertNotEqual(expected.uniqueAccessGroup, bundledStore.uniqueAccessGroup)
            for mask in 0..<8 {
                let environment = combination(mask)
                for identity in [app, service] {
                    let actual = CredentialsManager.resolvedCredentialsStore(
                        base: bundledStore, identity: identity, environment: environment
                    )
                    XCTAssertEqual(actual.uniqueServiceName, expected.uniqueServiceName)
                    XCTAssertEqual(actual.uniqueAccessGroup, expected.uniqueAccessGroup)
                }
                let normal = CredentialsManager.resolvedCredentialsStore(
                    base: bundledStore, identity: .application, environment: environment
                )
                XCTAssertEqual(normal.uniqueServiceName == bundledStore.uniqueServiceName, mask != 7)
            }
        }
    }

    func testMissingOrAmbiguousSignedIdentityCannotSelectProduction() {
        for id in [nil, "", "$(PRODUCT_BUNDLE_IDENTIFIER)", " app", "host..qa"] as [String?] {
            XCTAssertNil(StorageIdentity(bundleIdentifier: id, isExtension: false))
        }
        XCTAssertNil(StorageIdentity(bundleIdentifier: "xabber.ios", isExtension: true))
        XCTAssertNil(StorageIdentity(bundleIdentifier: StorageIdentity.defaultTestHost, isExtension: false,
                                     primaryIdentifier: StorageIdentity.defaultTestHost))
        XCTAssertNil(StorageIdentity(bundleIdentifier: "xabber.ios.xabber-push-extension", isExtension: false))
        XCTAssertEqual(StorageIdentity(bundleIdentifier: "xabber.ios", isExtension: false), .application)
        XCTAssertEqual(StorageIdentity(bundleIdentifier: "xabber.ios.xabber-push-extension", isExtension: true),
                       .application)
    }

    private func combination(_ mask: Int) -> [String: String] {
        let flags = hostedUnitTestEnvironment.sorted { $0.key < $1.key }
        var result: [String: String] = [:]
        for (index, item) in flags.enumerated() where mask & (1 << index) != 0 {
            result[item.key] = item.value
        }
        return result
    }

    private var bundledStore: CredentialsManager.CredentialsStore {
        CredentialsManager.CredentialsStore(
            uniqueServiceName: "xabber.ios",
            uniqueAccessGroup: "group.xabber.ios"
        )
    }

    private var hostedUnitTestEnvironment: [String: String] {
        [
            AppLaunchEnvironmentPolicy.hostedXCTestEnvironmentKey: "/tmp/test.xctestconfiguration",
            AppLaunchEnvironmentPolicy.disableAccountAutoconnectEnvironmentKey: "1",
            AppLaunchEnvironmentPolicy.isolatedStorageEnvironmentKey: "1"
        ]
    }
}
