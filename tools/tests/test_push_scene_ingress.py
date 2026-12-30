"""Check the scene entry point in the checkout, outside the installed iOS app."""
from pathlib import Path
import unittest


class PushSceneIngressTests(unittest.TestCase):
    def test_launch_forwards_the_original_request_and_action(self):
        path = Path(__file__).resolve().parents[2] / "xabber/application/AppRootCoordinator.swift"
        source = path.read_text(encoding="utf-8")
        begin = source.index("func start(connectionOptions: UIScene.ConnectionOptions")
        end = source.index("func rebuildRoot(userInfo:", begin)
        start = source[begin:end]
        self.assertRegex(
            start,
            r"_ = routeSceneNotificationRequest\(\s*launchNotificationResponse\.notification\.request,"
            r"\s*actionIdentifier: launchNotificationResponse\.actionIdentifier\s*\)",
        )
