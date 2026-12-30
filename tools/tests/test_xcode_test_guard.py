"""Saved test plans, no Xcode, real device, signing identity or live account required."""
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import xcode_test_guard as guard


def put(path, **values):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(plistlib.dumps(values))


class TestGuardTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.plan = self.root / "Debug_iphoneos26.0-arm64.xctestrun"
        self.folder = self.root / "Debug-iphoneos"
        self.app = self.folder / "xabber.app"
        self.ext = self.app / "PlugIns/xabber-push-extension.appex"
        self.runner = self.folder / "xabberUITests-Runner.app"
        self.plugin = self.app / "PlugIns/xabberTests.xctest"
        self.store = dict(uniqueServiceName="xabber.ios", uniqueAccessGroup="group.xabber.ios")
        config = patch.object(guard, "STORE", self.root / "source/credential_store.plist")
        put(config.start(), **self.store)
        self.addCleanup(config.stop)
        self.identifier = guard.DEFAULT_HOST
        self.unit = dict(BlueprintName="xabberTests", IsAppHostedTestBundle=True,
                         TestHostPath="__TESTROOT__/Debug-iphoneos/xabber.app",
                         TestHostBundleIdentifier=self.identifier,
                         TestBundlePath="__TESTHOST__/PlugIns/xabberTests.xctest",
                         EnvironmentVariables=dict.fromkeys(guard.FLAGS, "1"))
        self.ui = dict(BlueprintName="xabberUITests", IsUITestBundle=True,
                       TestHostPath="__TESTROOT__/Debug-iphoneos/xabberUITests-Runner.app",
                       TestHostBundleIdentifier="xabber.ios.xabberUITests.xctrunner",
                       TestBundlePath="__TESTHOST__/PlugIns/xabberUITests.xctest",
                       UITargetAppPath=self.unit["TestHostPath"])
        self.targets = dict(xabberTests=self.unit, xabberUITests=self.ui)
        self.product(self.identifier)
        put(self.plugin / "Info.plist", CFBundleIdentifier="xabber.ios.xabberTests")
        put(self.runner / "Info.plist", CFBundleIdentifier=self.ui["TestHostBundleIdentifier"])
        put(self.runner / "PlugIns/xabberUITests.xctest/Info.plist", CFBundleIdentifier="xabber.ios.xabberUITests")
        mock = patch.object(guard, "check_signature")
        self.signed = mock.start()
        self.addCleanup(mock.stop)

    def product(self, identifier):
        for path, suffix in [(self.app, ""), (self.ext, guard.PUSH_SUFFIX)]:
            put(path / "Info.plist", CFBundleIdentifier=identifier + suffix,
                XabberPrimaryBundleIdentifier=guard.PRIMARY, XabberKeychainAccessGroup="TEAM." + identifier,
                XabberApplicationGroup="group." + identifier)
            put(path / "credential_store.plist", **self.store)

    def validate(self):
        put(self.plan, **self.targets)
        return guard.validate_plan(self.plan, self.identifier, True, False)

    def test_multiple_targets_distinguish_ui_runner_and_app(self):
        targets = self.validate()
        self.assertEqual(set(targets), set(self.targets))
        self.assertIn(self.ext, [call.args[0] for call in self.signed.call_args_list])
        self.assertIn(self.runner, [call.args[0] for call in self.signed.call_args_list])

    def test_primary_plan_hosted_product_and_reverse(self):
        for planned, built in [(guard.PRIMARY, guard.DEFAULT_HOST), (guard.DEFAULT_HOST, guard.PRIMARY)]:
            self.product(built)
            self.unit["TestHostBundleIdentifier"] = planned
            for self.identifier in (planned, built):
                with self.assertRaises(guard.GuardError):
                    self.validate()

    def test_wrong_extension_or_service_or_group(self):
        for key in ["CFBundleIdentifier", "uniqueServiceName", "uniqueAccessGroup", "XabberKeychainAccessGroup",
                    "XabberApplicationGroup", "XabberPrimaryBundleIdentifier"]:
            self.product(self.identifier)
            path = self.ext / ("credential_store.plist" if key in self.store else "Info.plist")
            put(path, **{**plistlib.loads(path.read_bytes()), key: "unexpected"})
            with self.subTest(key=key), self.assertRaises(guard.GuardError):
                self.validate()

    def test_simulator_config_checks_both_groups_without_device_signing(self):
        for host in (guard.PRIMARY, self.identifier, "org.example.custom-qa"):
            self.product(host)
            guard.check_app(self.app, host, simulator=True)
            other = guard.PRIMARY if host != guard.PRIMARY else self.identifier
            for package in (self.app, self.ext):
                for key, prefix in [("XabberKeychainAccessGroup", "TEAM."), ("XabberApplicationGroup", "group.")]:
                    with self.subTest(host=host, package=package.name, key=key):
                        self.product(host)
                        info = package / "Info.plist"
                        put(info, **{**plistlib.loads(info.read_bytes()), key: prefix + other})
                        with self.assertRaises(guard.GuardError):
                            guard.check_app(self.app, host, simulator=True)

    def test_simulator_uses_embedded_entitlements_on_every_architecture(self):
        executable = self.app / "xabber"
        executable.touch()
        put(self.app / "Info.plist", CFBundleExecutable=executable.name)
        group = "TEAM." + self.identifier

        def dump(width, keychain):
            payload = plistlib.dumps({"application-identifier": group,
                                      "keychain-access-groups": keychain,
                                      "com.apple.security.application-groups": ["group." + self.identifier]})
            lines = []
            for offset in range(0, len(payload), 16):
                row = payload[offset:offset + 16]
                words = [row[i:i + width][::-1].hex() for i in range(0, len(row), width)]
                lines.append(f"{offset:016x}\t" + " ".join(words))
            return "\n".join(lines)

        arm, intel = dump(4, [group]), dump(1, [group])
        with patch("subprocess.check_output", side_effect=["arm64 x86_64", arm, intel]):
            guard.verify_entitlements(self.app, self.identifier, group, simulator=True)
        for stale in ("", dump(1, [group, "TEAM." + guard.PRIMARY])):
            with patch("subprocess.check_output", side_effect=["arm64 x86_64", arm, stale]):
                with self.assertRaises(guard.GuardError):
                    guard.verify_entitlements(self.app, self.identifier, group, simulator=True)

    def test_device_groups_are_shared_by_the_app_and_push_only_within_their_host(self):
        for host in [guard.PRIMARY, self.identifier, "org.example.custom-qa"]:
            for package, suffix in [(self.app, ""), (self.ext, guard.PUSH_SUFFIX)]:
                identifier = host + suffix
                group = "TEAM." + host
                signed = {"application-identifier": "TEAM." + identifier,
                          "keychain-access-groups": [group],
                          "com.apple.security.application-groups": ["group." + host]}
                with self.subTest(host=host, package=package.name), \
                        patch("subprocess.check_output", return_value=plistlib.dumps(signed)):
                    guard.verify_entitlements(package, identifier, group)

    def test_signed_test_host_and_push_cannot_keep_production_or_unexpected_groups(self):
        for package, suffix in [(self.app, ""), (self.ext, guard.PUSH_SUFFIX)]:
            identifier = self.identifier + suffix
            group = "TEAM." + self.identifier
            signed = {"application-identifier": "TEAM." + identifier,
                      "keychain-access-groups": [group],
                      "com.apple.security.application-groups": ["group." + self.identifier]}
            for key, prefix in [("keychain-access-groups", "TEAM."), ("com.apple.security.application-groups", "group.")]:
                production = prefix + guard.PRIMARY
                for values in ([], [production], [*signed[key], production], [*signed[key], prefix + "other"]):
                    with self.subTest(package=package.name, key=key, values=values), \
                            patch("subprocess.check_output", return_value=plistlib.dumps({**signed, key: values})):
                        with self.assertRaises(guard.GuardError):
                            guard.verify_entitlements(package, identifier, group)
            # A stale Info.plist and matching stale signature must also fail together.
            with patch("subprocess.check_output", return_value=plistlib.dumps({
                **signed, "keychain-access-groups": ["TEAM." + guard.PRIMARY],
                "com.apple.security.application-groups": ["group." + guard.PRIMARY]
            })):
                with self.assertRaises(guard.GuardError):
                    guard.verify_entitlements(package, identifier, "TEAM." + guard.PRIMARY)

    def test_ui_runner_has_no_shared_storage_entitlement(self):
        app_id = "TEAM." + guard.RUNNER
        signed = {"application-identifier": app_id, "keychain-access-groups": [app_id]}
        with patch("subprocess.check_output", return_value=plistlib.dumps(signed)):
            guard.verify_entitlements(self.runner, guard.RUNNER, None)
        for key, extra in [("keychain-access-groups", "TEAM.xabber.ios"),
                           ("com.apple.security.application-groups", "group.xabber.ios")]:
            with patch("subprocess.check_output", return_value=plistlib.dumps({**signed, key: [extra]})):
                with self.assertRaises(guard.GuardError):
                    guard.verify_entitlements(self.runner, guard.RUNNER, None)

    def test_old_app_path_even_when_it_exists(self):
        (self.folder / "old.app").symlink_to(self.app)
        self.unit["TestHostPath"] = "__TESTROOT__/Debug-iphoneos/old.app"
        with self.assertRaises(guard.GuardError):
            self.validate()

    def test_stale_ui_app_or_dependency(self):
        self.ui["UITargetAppPath"] = "__TESTROOT__/Release-iphoneos/xabber.app"
        with self.assertRaises(guard.GuardError):
            self.validate()
        self.ui["UITargetAppPath"] = self.unit["TestHostPath"]
        self.unit["DependentProductPaths"] = ["__TESTROOT__/Debug-iphoneos/stale.app"]
        with self.assertRaises(guard.GuardError):
            self.validate()

    def test_missing_plugin(self):
        (self.plugin / "Info.plist").unlink()
        with self.assertRaises(guard.GuardError):
            self.validate()

    def test_incomplete_or_conflicting_flags(self):
        for env in [{}, {guard.FLAGS[0]: "1"}, dict.fromkeys(guard.FLAGS, "0")]:
            self.unit["EnvironmentVariables"] = env
            with self.assertRaises(guard.GuardError):
                self.validate()
        for key in guard.FLAGS:
            with self.assertRaises(guard.GuardError):
                guard.settings({"TEST_RUNNER_" + key: "1"}, [])

    def test_conflicting_build_settings(self):
        flags = {"TEST_RUNNER_" + k: "1" for k in guard.FLAGS}
        for extra in [["XABBER_APP_BUNDLE_IDENTIFIER=xabber.ios"], ["SYMROOT=old"], ["-xctestrun", "stale"],
                      ["CODE_SIGN_ENTITLEMENTS=wrong.entitlements"], ["XABBER_APP_ENTITLEMENTS=wrong.entitlements"]]:
            with self.assertRaises(guard.GuardError):
                guard.settings(flags, extra)
        with self.assertRaises(guard.GuardError):
            guard.settings({**flags, "XABBER_HOSTED_TEST_BUNDLE_IDENTIFIER": guard.PRIMARY}, [])

    def test_signing_and_configuration_cannot_be_replaced_by_arguments_or_environment(self):
        for extra in [["-xcconfig", "stale.xcconfig"], ["XCODE_XCCONFIG_FILE=stale.xcconfig"],
                      ["INFOPLIST_FILE=stale.plist"], ["CODE_SIGN_IDENTITY=other"],
                      ["CODE_SIGNING_ALLOWED=NO"], ["OTHER_CODE_SIGN_FLAGS=--entitlements wrong"],
                      ["DEVELOPMENT_TEAM=other"], ["PROVISIONING_PROFILE_SPECIFIER=other"],
                      ["CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*]=wrong"], ["CODE_SIGN_ENTITLEMENTS =wrong"],
                      ["XABBER_APP_ENTITLEMENTS+=wrong"], ["@overrides"]]:
            with self.subTest(extra=extra), self.assertRaises(guard.GuardError):
                guard.settings({}, extra)
        with self.assertRaises(guard.GuardError):
            guard.settings({"XCODE_XCCONFIG_FILE": "untrusted.xcconfig"}, [])
        # The localization job explicitly asks for ad hoc simulator signing.
        self.assertEqual(guard.settings({}, ["CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-"], simulator=True),
                         (guard.PRIMARY, False))

    def test_ordinary_install_cannot_include_unit_tests(self):
        self.product(guard.PRIMARY)
        with self.assertRaises(guard.GuardError):
            guard.check_app(self.app, guard.PRIMARY, False, standalone=True)

    def test_missing_method_zero_skipped_or_wrong_bundle(self):
        requested = ["xabberTests/IsolationTests/testLaunch"]
        method = dict(nodeType="Test Case", name="testLaunch()", nodeIdentifier="IsolationTests/testLaunch()",
                      result="Passed")
        node = dict(nodeType="Unit test bundle", name="xabberTests", children=[method])
        self.assertEqual(guard.completed({"testNodes": [node]}, requested), 1)
        for obj in [[], [{**node, "children": []}], [{**node, "name": "other"}],
                    [{**node, "children": [{**method, "result": "Skipped"}]}],
                    [{**node, "children": [{**method, "nodeIdentifier": "IsolationTests/testOther()"}]}]]:
            with self.assertRaises(guard.GuardError):
                guard.completed({"testNodes": obj}, requested)

    def test_unexpected_launch_even_if_correct_host_also_present(self):
        launches = "Launched app with identifier: " + self.identifier + " (pid = 20)"
        guard.check_launches(launches, {self.identifier})
        for log in ["", launches + "\nLaunched app with identifier: xabber.ios (pid = 21)"]:
            with self.assertRaises(guard.GuardError):
                guard.check_launches(log, {self.identifier})

    def test_build_plan_gets_exact_pair_only_if_xcode_omitted_both(self):
        self.unit["EnvironmentVariables"] = {}
        put(self.plan, **self.targets)
        prepared = guard.prepare(self.plan, self.identifier, True, False)
        self.assertNotEqual(prepared, self.plan)
        self.assertEqual(set(guard.validate_plan(prepared, self.identifier, True, False)), set(self.targets))
        self.unit["EnvironmentVariables"] = {guard.FLAGS[0]: "1"}
        put(self.plan, **self.targets)
        with self.assertRaises(guard.GuardError):
            guard.prepare(self.plan, self.identifier, True, False)

    def test_invalid_entitlements(self):
        values = {"application-identifier": "TEAM." + self.identifier, "keychain-access-groups": ["TEAM.other"]}
        with patch("subprocess.run") as verify, patch("subprocess.check_output", return_value=plistlib.dumps(values)):
            verify.return_value.returncode = 0
            with self.assertRaises(guard.GuardError):
                guard.verify_entitlements(self.app, self.identifier, "TEAM.xabber.ios")

    def test_selected_multiple_methods_require_each(self):
        bundle = dict(nodeType="Unit test bundle", name="xabberTests", children=[
            dict(nodeType="Test Case", nodeIdentifier="IsolationTests/testLaunch()", result="Passed")
        ])
        with self.assertRaises(guard.GuardError):
            guard.completed({"testNodes": [bundle]}, [
                "xabberTests/IsolationTests/testLaunch", "xabberTests/IsolationTests/testMissing"
            ])

    def test_explicit_ui_application_differs_from_runner_and_installed_app(self):
        target = ["xabberUITests/ArchiveLoadingLiveDeviceTests/testOpen"]
        self.assertEqual(guard.ui_identifier(target, self.identifier), guard.PRIMARY)
        self.assertEqual(guard.ui_identifier(["xabberUITests/AvatarPickerScreenUITests"], self.identifier),
                         self.identifier)
        with self.assertRaises(guard.GuardError):
            guard.ui_identifier(target + ["xabberUITests/AvatarPickerScreenUITests"], self.identifier)

    def test_missing_ui_launch_or_wrong_target(self):
        guard.check_ui_activity(["Launch " + self.identifier], self.identifier)
        guard.check_ui_activity(["Activate " + guard.PRIMARY], guard.PRIMARY)
        for activities in [[], ["Launch " + guard.PRIMARY], ["Launch " + self.identifier, "Activate " + guard.PRIMARY]]:
            with self.assertRaises(guard.GuardError):
                guard.check_ui_activity(activities, self.identifier)

    def test_interrupted_build_cannot_reuse_ready_file(self):
        root = self.root / "Build/TestProducts" / self.identifier
        root.mkdir(parents=True)
        proof = root / "Debug-iphoneos.ready"
        proof.write_text("stale.verified.xctestrun")
        common = ["-derivedDataPath", str(self.root), "-scheme", "Debug", "-destination", "platform=iOS,id=fixture"]
        flags = {"TEST_RUNNER_" + k: "1" for k in guard.FLAGS}
        with patch.dict(guard.os.environ, flags, clear=True), patch("subprocess.run", side_effect=KeyboardInterrupt) as run:
            with self.assertRaises(KeyboardInterrupt):
                guard.run_tests("build-for-testing", common, [], self.root, {})
            self.assertFalse(proof.exists())
            self.assertIn("XABBER_APP_BUNDLE_IDENTIFIER=" + self.identifier, run.call_args.args[0])
            self.assertIn("XABBER_PUSH_EXTENSION_BUNDLE_IDENTIFIER=" + self.identifier + guard.PUSH_SUFFIX,
                          run.call_args.args[0])
            self.assertIn("XABBER_APP_ENTITLEMENTS=xabber/HostedTests.entitlements", run.call_args.args[0])
            with self.assertRaises(guard.GuardError):
                guard.run_tests("test-without-building", common, [], self.root, {})
            run.assert_called_once()

    def test_custom_build_uses_test_entitlements_and_checks_the_actual_product(self):
        common = ["-derivedDataPath", str(self.root), "-scheme", "Debug",
                  "-destination", "platform=iOS Simulator,id=fixture"]
        args = ["-configuration", "Release", "XABBER_APP_BUNDLE_IDENTIFIER=" + self.identifier]
        with patch.dict(guard.os.environ, {}, clear=True), patch("subprocess.run") as run, \
                patch.object(guard, "check_app") as check:
            guard.run_tests("build", common, args, self.root, {})
            run.assert_called_once()
            command = run.call_args.args[0]
            self.assertIn("build", command)
            self.assertIn("XABBER_APP_ENTITLEMENTS=xabber/HostedTests.entitlements", command)
            self.assertIn("XABBER_PUSH_EXTENSION_BUNDLE_IDENTIFIER=" + self.identifier + guard.PUSH_SUFFIX, command)
            check.assert_called_once_with(self.root / "Build/Products/Release-iphonesimulator/xabber.app",
                                          self.identifier, True, standalone=True)

    def test_primary_build_remains_transparent_to_signing_and_configuration(self):
        common = ["-derivedDataPath", str(self.root), "-scheme", "Debug"]
        args = ["-xcconfig", "production.xcconfig", "CODE_SIGNING_ALLOWED=NO",
                "PROVISIONING_PROFILE_SPECIFIER=production"]
        with patch.dict(guard.os.environ, {}, clear=True), patch("subprocess.run") as run:
            guard.run_tests("build", common, args, self.root, {})
            run.assert_called_once_with(["xcodebuild", *common, "build", *args], check=True)
            for selection in ["XABBER_APP_BUNDLE_IDENTIFIER=" + self.identifier,
                              "PRODUCT_BUNDLE_IDENTIFIER=" + self.identifier,
                              "XABBER_APP_ENTITLEMENTS=custom.entitlements"]:
                with self.assertRaises(guard.GuardError):
                    guard.run_tests("build", common, [*args, selection], self.root, {})
            run.assert_called_once()

    def test_device_test_launch_policy_is_checked_before_install(self):
        names = {"xabberTests"}
        for identifier, isolated, simulator in [(guard.PRIMARY, False, False), (guard.DEFAULT_HOST, False, True)]:
            with self.assertRaises(guard.GuardError):
                guard.check_launch_policy(names, identifier, isolated, simulator)
        guard.check_launch_policy(names, guard.PRIMARY, False, True)
        guard.check_launch_policy(names, guard.DEFAULT_HOST, True, False)
        guard.check_launch_policy({"xabberUITests"}, "xabber.ios.codex-chat-performance", False, True)

    def test_wrong_ui_runner_cannot_use_application_identifier(self):
        self.ui["TestHostBundleIdentifier"] = self.identifier
        with self.assertRaises(guard.GuardError):
            self.validate()

    def test_device_trace_identifies_host(self):
        guard.check_launches("RemotePath '/private/var/example/xabber.app' for bundleIdentifier: " + self.identifier,
                             {self.identifier})
        with self.assertRaises(guard.GuardError):
            guard.check_launches("RemotePath '/private/var/example/xabber.app' for bundleIdentifier: " + guard.PRIMARY,
                                 {self.identifier})
