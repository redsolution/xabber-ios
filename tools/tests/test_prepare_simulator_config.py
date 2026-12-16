import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import uuid
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]


class PrepareSimulatorConfigTests(unittest.TestCase):
    def test_subscription_namespace_is_a_valid_uuid(self):
        with tempfile.TemporaryDirectory() as temporary_directory:
            app_directory = Path(temporary_directory) / "xabber"
            app_directory.mkdir()
            for example in (REPO_ROOT / "xabber").glob("*.example"):
                shutil.copy(example, app_directory / example.name)

            subprocess.run(
                [sys.executable, str(REPO_ROOT / "tools/ci/prepare_simulator_config.py"), str(app_directory)],
                check=True,
            )

            with (app_directory / "subscribtions_secret.plist").open("rb") as plist:
                namespace = plistlib.load(plist)["uuid_ns"]
            self.assertEqual(str(uuid.UUID(namespace)), namespace.lower())


if __name__ == "__main__":
    unittest.main()
