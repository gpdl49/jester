import os
from pathlib import Path
import plistlib
import subprocess
from tempfile import TemporaryDirectory
import unittest


VERIFY = Path(__file__).with_name("verify-archive.sh")


class VerifyArchiveTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.archive = Path(directory.name) / "Jester.xcarchive"
        self.app = self.archive / "Products/Applications/Jester.app"
        self.app.mkdir(parents=True)
        self.info = {
            "DTSDKName": "iphoneos27.2",
            "CFBundleIdentifier": "xyz.vidur.jester",
            "CFBundleDisplayName": "Jester",
            "CFBundleShortVersionString": "0.1.0",
            "CFBundleVersion": "42",
            "MinimumOSVersion": "17.0",
            "UIDeviceFamily": [1, 2],
            "JesterOIDCClientID": "",
        }

    def verify(self, client_id=""):
        (self.app / "Info.plist").write_bytes(plistlib.dumps(self.info))
        return subprocess.run(
            ["bash", str(VERIFY), str(self.archive), "0.1.0", "42"],
            capture_output=True,
            text=True,
            env={**os.environ, "IOS_OIDC_CLIENT_ID": client_id},
            check=False,
        )

    def test_unsigned_archive_needs_no_client_id(self):
        result = self.verify()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("0.1.0 (42)", result.stdout)

    def test_archive_rejects_metadata_mismatches(self):
        for key, bad_value in {
            "DTSDKName": "iphoneos26.0",
            "CFBundleIdentifier": "xyz.vidur.wardrobe",
            "CFBundleDisplayName": "Wardrobe",
            "CFBundleShortVersionString": "0.0.1",
            "CFBundleVersion": "41",
            "MinimumOSVersion": "26.0",
            "UIDeviceFamily": [1],
            "JesterOIDCClientID": "fixture-client",
        }.items():
            with self.subTest(key=key):
                original = self.info[key]
                self.info[key] = bad_value
                result = self.verify()
                self.info[key] = original
                self.assertEqual(result.returncode, 1)
                self.assertIn(key, result.stderr)
                self.assertNotIn(str(bad_value), result.stderr)

    def test_distribution_requires_client_icon_and_encryption_declaration(self):
        client_id = "123456@jester-ios"
        result = self.verify(client_id)
        self.assertIn("JesterOIDCClientID", result.stderr)
        self.assertNotIn(client_id, result.stderr)

        self.info["JesterOIDCClientID"] = client_id
        result = self.verify(client_id)
        self.assertIn("CFBundleIconName", result.stderr)

        self.info["CFBundleIcons"] = {
            "CFBundlePrimaryIcon": {"CFBundleIconName": "AppIcon"}
        }
        result = self.verify(client_id)
        self.assertIn("compiled Jester AppIcon", result.stderr)

        (self.app / "Assets.car").write_bytes(b"fixture")
        result = self.verify(client_id)
        self.assertIn("export compliance declaration", result.stderr)

        self.info["ITSAppUsesNonExemptEncryption"] = False
        result = self.verify(client_id)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn(client_id, result.stdout)


if __name__ == "__main__":
    unittest.main()
