#!/usr/bin/python3
"""Verify the exact signed Xabber products and XCResult used by the cached runner."""
import fcntl
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

PRIMARY = "xabber.ios"
DEFAULT_HOST = PRIMARY + ".codex-hosted-tests"
PUSH_SUFFIX = ".xabber-push-extension"
FLAGS = ("XABBER_DISABLE_ACCOUNT_AUTOCONNECT", "XABBER_ISOLATED_STORAGE")
RUNNER = PRIMARY + ".xabberUITests.xctrunner"
STORE = Path(__file__).resolve().parents[1] / "xabber/credential_store.plist"


class GuardError(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise GuardError(reason)


def settings(env, args):
    flags = [env.get("TEST_RUNNER_" + key) for key in FLAGS]
    isolated = any(value is not None for value in flags)
    require(not isolated or flags == ["1", "1"], "both test isolation flags must be 1")
    host = env.get("XABBER_HOSTED_TEST_BUNDLE_IDENTIFIER", DEFAULT_HOST)
    require(isolated or "XABBER_HOSTED_TEST_BUNDLE_IDENTIFIER" not in env, "host requires both isolation flags")
    options = {}
    for arg in args:
        key, _, value = arg.partition("=")
        require(key not in {"SYMROOT", "CONFIGURATION_BUILD_DIR", "BUILT_PRODUCTS_DIR", "PRODUCT_BUNDLE_IDENTIFIER",
                            "-xctestrun", "-scheme", "-workspace", "-derivedDataPath", "DSTROOT",
                            "test", "test-without-building", "build-for-testing", "install", "clean"},
                "conflicting build action, plan or product override")
        if key in {"XABBER_APP_BUNDLE_IDENTIFIER", "XABBER_PUSH_EXTENSION_BUNDLE_IDENTIFIER"}:
            require(key not in options, "duplicate bundle setting")
            options[key] = value
    expected = host if isolated else options.get("XABBER_APP_BUNDLE_IDENTIFIER", PRIMARY)
    require(re.fullmatch(r"[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+", expected) and not expected.endswith(PUSH_SUFFIX)
            and not (isolated and expected == PRIMARY), "invalid or overlapping application identifier")
    require(options.get("XABBER_APP_BUNDLE_IDENTIFIER", expected) == expected
            and options.get("XABBER_PUSH_EXTENSION_BUNDLE_IDENTIFIER", expected + PUSH_SUFFIX) == expected + PUSH_SUFFIX,
            "conflicting app or extension identifier")
    return expected, isolated


def read_plist(path):
    require(path.is_file(), "missing " + path.parent.name + "/" + path.name)
    return plistlib.loads(path.read_bytes())


def check_signature(path, identifier, simulator, group=None):
    cmd = ["codesign", "--verify", "--strict", "--deep", str(path)]
    require(subprocess.run(cmd, capture_output=True).returncode == 0, "invalid signature: " + path.name)
    if simulator:
        return  # Ad hoc simulator signatures don't contain a device App ID.
    verify_entitlements(path, identifier, group)


def verify_entitlements(path, identifier, group):
    raw = subprocess.check_output(["codesign", "-d", "--entitlements", ":-", str(path)], stderr=subprocess.PIPE)
    entitlements = plistlib.loads(raw)
    app_id = entitlements.get("application-identifier", "")
    prefix, _, bundle_id = app_id.partition(".")
    require(prefix and bundle_id == identifier, "signed application identifier mismatch: " + path.name)
    if group:
        require(group == prefix + "." + PRIMARY and group in entitlements.get("keychain-access-groups", []),
                "signed Keychain group mismatch: " + path.name)


def check_app(app, expected, simulator, standalone=False):
    require(not standalone or not any(app.rglob("*.xctest")), "test plugin in ordinary application")
    push = app / "PlugIns/xabber-push-extension.appex"
    require(list((app / "PlugIns").glob("*.appex")) == [push], "missing or unexpected push extension")
    base = read_plist(STORE)
    groups = set()
    for path, identifier in ((app, expected), (push, expected + PUSH_SUFFIX)):
        require(not path.is_symlink(), "linked product outside build")
        info = read_plist(path / "Info.plist")
        require(info["CFBundleIdentifier"] == identifier and info.get("XabberPrimaryBundleIdentifier") == PRIMARY,
                "wrong app or extension storage identity: " + path.name)
        store = read_plist(path / "credential_store.plist")
        for key in ("uniqueServiceName", "uniqueAccessGroup"):
            require(store.get(key) and store[key] == base[key], "unexpected credential configuration")
        group = info.get("XabberKeychainAccessGroup", "")
        require(re.fullmatch(r"[A-Za-z0-9]+\.xabber\.ios", group), "invalid Keychain group")
        groups.add(group)
        check_signature(path, identifier, simulator, group)
    require(len(groups) == 1, "app and extension Keychain groups differ")


def check_flags(target, isolated):
    values = {}
    for name in ("EnvironmentVariables", "TestingEnvironmentVariables"):
        env = target.get(name, {})
        for key in FLAGS:
            if key in env:
                require(isolated and env[key] == "1", "unexpected isolation flag in plan")
                values[key] = env[key]
    require(not isolated or len(values) == 2, "incomplete isolation flags in plan")


def validate_plan(plan, expected, isolated, simulator):
    """Only accept the products next to this plan. Do not repair stale IDs or paths."""
    root = plan.parent.resolve()
    data = read_plist(plan)
    targets = {key: value for key, value in data.items() if not key.startswith("__")}
    require(targets and targets.keys() <= {"xabberTests", "xabberUITests"}, "unknown or empty test plan")
    folder = None
    for name, target in targets.items():
        ui = name == "xabberUITests"
        require(target.get("BlueprintName", name) == name and
                target.get("IsUITestBundle" if ui else "IsAppHostedTestBundle"), "unexpected test target")
        raw = target["TestHostPath"]
        path = Path(raw)
        suffix = "-iphonesimulator" if simulator else "-iphoneos"
        require(path.parent.name.endswith(suffix) and raw == "__TESTROOT__/" + path.parent.name + "/" +
                ("xabberUITests-Runner.app" if ui else "xabber.app"), "unexpected TestHostPath")
        here = root / path.parent.name
        require(not here.is_symlink() and (folder is None or here == folder), "mixed or linked products")
        folder = here
        host = folder / path.name
        host_id = RUNNER if ui else expected
        require(target["TestHostBundleIdentifier"] == host_id and not host.is_symlink() and
                read_plist(host / "Info.plist")["CFBundleIdentifier"] == host_id, "stale TestHostBundleIdentifier")
        plugin = host / "PlugIns" / (name + ".xctest")
        require(target["TestBundlePath"] == "__TESTHOST__/PlugIns/" + plugin.name and
                plugin.resolve() == plugin and
                read_plist(plugin / "Info.plist")["CFBundleIdentifier"] == PRIMARY + "." + name, "wrong XCTest module")
        prefix = "__TESTROOT__/" + folder.name + "/"
        if ui:
            require(target["UITargetAppPath"] == prefix + "xabber.app" and
                    target.get("UITargetAppBundleIdentifier", expected) == expected, "wrong UI application")
            check_signature(host, host_id, simulator)
        else:
            check_flags(target, isolated)
        require(not target.get("IsUITestBundle") or ui, "conflicting test target metadata")
        for dependency in target.get("DependentProductPaths", []):
            require(dependency in {prefix + item for item in (
                "xabber.app", "xabber-push-extension.appex", "xabberUITests-Runner.app",
                "xabber.app/PlugIns/xabberTests.xctest", "xabberUITests-Runner.app/PlugIns/xabberUITests.xctest")},
                "stale product dependency")
    check_app(folder / "xabber.app", expected, simulator)
    return targets


def completed(report, requested):
    cases = []

    def visit(node, bundle=None):
        if node["nodeType"].lower().endswith("test bundle"):
            bundle = node["name"]
        if bundle and node["nodeType"] == "Test Case" and node.get("result") in ("Passed", "Failed", "Expected Failure"):
            cases.append(bundle + "/" + node["nodeIdentifier"].removesuffix("()"))
        for child in node.get("children", []):
            visit(child, bundle)

    for node in report["testNodes"]:
        visit(node)
    require(cases, "zero completed test methods")
    for selector in requested:
        key = selector.removesuffix("()")
        require(any(case == key or case.startswith(key + "/") for case in cases),
                "requested test did not run: " + key)
    return len(cases)


PROBE = "xabberUITests/XabberAutomationPreflightTests/testAutomationAvailable"


def ui_identifier(selectors, default):
    # These two live suites explicitly activate the already installed main app.
    explicit = ("xabberUITests/ArchiveLoadingLiveDeviceTests", "xabberUITests/OMEMOThreeClientLiveUITests")
    ids = {PRIMARY if s.startswith(explicit) else default for s in selectors
           if s.startswith("xabberUITests/") and not s.startswith("xabberUITests/XabberAutomationPreflightTests")}
    require(len(ids) <= 1, "select just one UI application per run")
    return next(iter(ids), default)


def check_ui_activity(activities, identifier):
    launches = {item.split(" ", 1)[1] for item in activities if item.startswith(("Launch ", "Activate "))}
    require(launches == {identifier}, "UI automation opened a different application or target evidence missing")


def check_launches(log, expected, ui_app=None):
    ids = set(re.findall(r"(?:Launched app with identifier: |RemotePath '[^'\n]+' for bundleIdentifier: )"
                         r"([a-zA-Z0-9_.-]+)", log))
    # Activating an already running live target need not create a new PID.
    require(ids == expected or (ui_app and ids == expected | {ui_app}),
            "actual test host differs from verified plan or launch evidence missing")


def ui_activity(tool, result, nodes):
    for node in nodes:
        if node["nodeType"] == "Test Case" and node.get("result") in ("Passed", "Failed"):
            raw = subprocess.check_output(tool + ["get", "test-results", "activities", "--path", result,
                                                   "--test-id", node["nodeIdentifier"]], stderr=subprocess.PIPE)
            yield from re.findall(r'"title"\s*:\s*"((?:Launch|Activate) [a-zA-Z0-9_.-]+)"', raw.decode())
        elif node["nodeType"].lower() != "unit test bundle":
            yield from ui_activity(tool, result, node.get("children", []))


def prepare(source, expected, isolated, simulator):
    """Xcode can pass TEST_RUNNER_* out of band. Pin both flags in the verified copy."""
    data = read_plist(source)
    if isolated and "xabberTests" in data:
        unit = data["xabberTests"]
        env = unit.setdefault("EnvironmentVariables", {})
        if not any(key in scope for key in FLAGS for scope in (env, unit.get("TestingEnvironmentVariables", {}))):
            env.update(dict.fromkeys(FLAGS, "1"))
    verified = source.with_suffix(".verified.xctestrun")
    with tempfile.NamedTemporaryFile(dir=source.parent, suffix=".xctestrun", delete=False) as tmp:
        temp = Path(tmp.name)
    try:
        temp.write_bytes(plistlib.dumps(data))
        validate_plan(temp, expected, isolated, simulator)
        temp.replace(verified)
    finally:
        temp.unlink(missing_ok=True)
    return verified


def result_evidence(result, selectors, hosts, ui_app=None):
    tool = ["xcrun", "xcresulttool"]
    report = subprocess.check_output(tool + ["get", "test-results", "tests", "--path", result], stderr=subprocess.PIPE)
    report = json.loads(report)
    count = completed(report, selectors)
    if ui_app:
        check_ui_activity(ui_activity(tool, result, report["testNodes"]), ui_app)
    with tempfile.TemporaryDirectory() as folder:
        logs = Path(folder) / "diagnostics"
        subprocess.run(tool + ["export", "diagnostics", "--path", result, "--output-path", logs],
                       check=True, capture_output=True)
        session = "\n".join(p.read_text(errors="replace") for p in logs.rglob("Session-*.log"))
        check_launches(session, hosts, ui_app)
    return count


def option(args, name, default=None):
    if name not in args:
        return default
    index = args.index(name)
    require(args.count(name) == 1 and index + 1 < len(args), "invalid option " + name)
    return args[index + 1]


def without(args, *keys):
    omit = {i + delta for i, arg in enumerate(args) if arg in keys for delta in (0, 1)}
    return [arg for i, arg in enumerate(args) if i not in omit]


def check_launch_policy(names, expected, isolated, simulator):
    if "xabberTests" in names:
        require(isolated or (simulator and expected == PRIMARY),
                "device and dedicated host unit tests require both isolation flags")


def run_tests(action, common, args, work, status):
    expected, isolated = settings(os.environ, args)
    destination = option(common + args, "-destination", "")
    require("platform=iOS" in destination, "set XABBER_DESTINATION to an explicit iOS destination")
    if "-destination" in args:
        common = [*common, "-destination", destination]
        args = without(args, "-destination")
    simulator = "platform=iOS Simulator" in destination
    scheme = option(common, "-scheme")
    require(Path(scheme).name == scheme and scheme not in (".", ".."), "invalid scheme")
    default_root = Path(option(common, "-derivedDataPath")) / "Build/TestProducts"
    root = Path(os.environ.get("XABBER_TEST_PRODUCTS_ROOT", default_root)).resolve() / expected
    root.mkdir(exist_ok=True, parents=True)
    # A second build cannot replace products between signature validation and launch.
    with (root / ".xcode-test.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return run_locked(action, common, args, work, status, expected, isolated, root, simulator, scheme)


def run_locked(action, common, args, work, status, expected, isolated, root, simulator, scheme):
    platform = "iphonesimulator" if simulator else "iphoneos"
    selected = [s.split(":", 1)[1] for s in args if s.startswith("-only-testing:")]
    result = Path(option(args, "-resultBundlePath", work / "run.xcresult"))
    status.update(application=expected, isolated=isolated, platform=platform, stage="preflight")
    if result.parent != work:
        status["output"] = result.with_suffix(".guard.json")
    else:
        status["output"] = root / (scheme + "-" + platform + ".guard.json")
    # Keep one pointer to the last fully validated plan. Invalidate before any
    # build, including one interrupted before Xcode writes a new .xctestrun.
    pointer = root / (scheme + "-" + platform + ".ready")
    if action != "test-without-building":
        pointer.unlink(missing_ok=True)
        build = without(args, "-resultBundlePath", "-resultStreamPath")
        if isolated:
            build += ["XABBER_APP_BUNDLE_IDENTIFIER=" + expected,
                      "XABBER_PUSH_EXTENSION_BUNDLE_IDENTIFIER=" + expected + PUSH_SUFFIX]
        for attempt in range(2):
            subprocess.run(["xcodebuild", *common, "build-for-testing", *build, "SYMROOT=" + str(root)], check=True)
            plans = [p for p in root.glob("*.xctestrun")
                     if p.name.startswith(scheme + "_" + platform) and not p.name.endswith(".verified.xctestrun")]
            require(len(plans) == 1, "no unambiguous generated test plan")
            try:
                plan = prepare(plans[0], expected, isolated, simulator)
                break
            except GuardError as error:
                if attempt or str(error) != "stale TestHostBundleIdentifier":
                    raise
                print("Xabber test guard: stale host, rebuilding once without installing", file=sys.stderr)
        pointer.write_text(plan.name)
    else:
        require(pointer.is_file(), "no completed build-for-testing for this app and platform")
        plan = root / pointer.read_text()
        require(plan.parent == root and not plan.is_symlink() and plan.name.endswith(".verified.xctestrun"),
                "unexpected saved test plan")
    targets = validate_plan(plan, expected, isolated, simulator)
    names = {s.split("/")[0] for s in selected} or set(targets)
    require(names <= targets.keys(), "requested test target missing")
    if action == "build-for-testing":
        status["stage"] = "verified"
        return
    check_launch_policy(names, expected, isolated, simulator)
    if not simulator and "xabberUITests" in names and expected == PRIMARY:
        primary = root / Path(targets["xabberUITests"]["UITargetAppPath"]).parent.name / "xabber.app"
        require(not any(primary.rglob("*.xctest")), "use a dedicated host to avoid installing unit tests on the main app")
    hosts = {RUNNER if name == "xabberUITests" else expected for name in names}
    ui_app = None
    ui_tests = [s for s in selected if s.startswith("xabberUITests")]
    if RUNNER in hosts and (not ui_tests or any(not s.startswith(PROBE.rsplit("/", 1)[0]) for s in ui_tests)):
        ui_app = ui_identifier(ui_tests, expected)
        status["ui_application"] = ui_app
    # Exclude build settings, a scheme or a workspace cannot accompany -xctestrun.
    run = without(common, "-scheme", "-workspace", "-configuration")
    run += [a for a in without(args, "-resultBundlePath", "-jobs", "-scmProvider")
            if not re.match(r"[a-zA-Z0-9_]+=", a)]
    base = ["xcodebuild", *run, "test-without-building", "-xctestrun", str(plan)]
    if not simulator and "xabberUITests" in names:
        status["stage"] = "ui-automation"
        probe = work / "automation.xcresult"
        check = [a for a in base if not a.startswith(("-only-testing:", "-skip-testing:"))]
        method = PROBE
        try:
            subprocess.run([*check, "-only-testing:" + method, "-resultBundlePath", probe], check=True)
            result_evidence(probe, [method], {RUNNER})
        except (GuardError, subprocess.CalledProcessError) as error:
            raise GuardError("UI automation unavailable or not confirmed, feature tests not started") from error
    status["stage"] = "test"
    rc = subprocess.run([*base, "-resultBundlePath", result]).returncode
    require(result.is_dir(), "missing test result")
    status["completed"] = result_evidence(result, selected or sorted(names), hosts, ui_app)
    status["hosts"] = sorted(hosts)
    if rc:
        raise subprocess.CalledProcessError(rc, "test-without-building")
    status["stage"] = "passed"


def main(args):
    status = {}
    try:
        if args[0] == "verify-app":
            check_app(Path(args[1]), PRIMARY, "--simulator" in args, standalone=True)
        else:
            split = args.index("--")
            with tempfile.TemporaryDirectory() as work:
                run_tests(args[0], args[1:split], args[split+1:], Path(work), status)
        return 0
    except GuardError as error:
        status["failure"] = str(error).split(":")[0]
        print("error: Xabber test guard:", error, file=sys.stderr)
        return 65
    except subprocess.CalledProcessError as error:
        status["failure"] = "xcode-command"
        print("error: Xabber test guard: command failed at", status.get("stage", "verification"), file=sys.stderr)
        return error.returncode or 65
    except (OSError, KeyError, ValueError, TypeError, plistlib.InvalidFileException, IndexError) as error:
        status["failure"] = "invalid-input-or-result"
        print("error: Xabber test guard: invalid input or result", type(error).__name__, file=sys.stderr)
        return 65
    finally:
        output = status.pop("output", None)
        if output:
            output.write_text(json.dumps(status, sort_keys=True) + "\n")
            print("Xabber test guard:", status.get("stage"), "completed:", status.get("completed", 0))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
