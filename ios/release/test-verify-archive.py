import json
import os
from pathlib import Path
import plistlib
import subprocess
from tempfile import TemporaryDirectory
import unittest


VERIFY = Path(__file__).with_name("verify-archive.sh")
ICON = {"CFBundlePrimaryIcon": {"CFBundleIconName": "AppIcon"}}
# Stands in for `xcrun assetutil --info Assets.car` by printing the file.
FAKE_XCRUN = """#!/bin/sh
[ "$1" = assetutil ] && [ "$2" = --info ] && cat "$3"
"""


def icon_rendition(**overrides):
    return {
        "Name": "AppIcon",
        "AssetType": "Icon Image",
        "PixelWidth": 1024,
        "Opaque": True,
        **overrides,
    }


class VerifyArchiveTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.archive = Path(directory.name) / "Jester.xcarchive"
        self.app = self.archive / "Products/Applications/Jester.app"
        self.app.mkdir(parents=True)
        self.bin = Path(directory.name) / "bin"
        self.bin.mkdir()
        (self.bin / "xcrun").write_text(FAKE_XCRUN)
        (self.bin / "xcrun").chmod(0o755)
        self.catalog = json.dumps(
            [
                {"AssetStorageVersion": "fixture"},
                icon_rendition(Idiom="phone"),
                icon_rendition(Idiom="pad"),
            ]
        )
        self.info = {
            "DTSDKName": "iphoneos27.2",
            "CFBundleIdentifier": "xyz.vidur.jester",
            "CFBundleDisplayName": "Jester",
            "CFBundleShortVersionString": "0.1.0",
            "CFBundleVersion": "42",
            "MinimumOSVersion": "17.0",
            "UIDeviceFamily": [1, 2],
            "JesterOIDCClientID": "",
            "ITSAppUsesNonExemptEncryption": False,
            "CFBundleIcons": ICON,
            "CFBundleIcons~ipad": ICON,
        }

    def verify(self, client_id=""):
        (self.app / "Info.plist").write_bytes(plistlib.dumps(self.info))
        catalog = self.app / "Assets.car"
        catalog.unlink(missing_ok=True)
        if self.catalog is not None:
            catalog.write_text(self.catalog)
        return subprocess.run(
            ["bash", str(VERIFY), str(self.archive), "0.1.0", "42"],
            capture_output=True,
            text=True,
            env={
                **os.environ,
                "IOS_OIDC_CLIENT_ID": client_id,
                "PATH": f"{self.bin}{os.pathsep}{os.environ['PATH']}",
            },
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
            "ITSAppUsesNonExemptEncryption": True,
            "CFBundleIcons": {"CFBundlePrimaryIcon": {"CFBundleIconName": "Web"}},
            "CFBundleIcons~ipad": {},
        }.items():
            with self.subTest(key=key):
                original = self.info[key]
                self.info[key] = bad_value
                result = self.verify()
                self.info[key] = original
                self.assertEqual(result.returncode, 1)
                self.assertIn(key, result.stderr)
                self.assertNotIn(str(bad_value), result.stderr)

    def test_export_compliance_must_be_boolean_false(self):
        for bad_value in ("NO", 0, None):
            with self.subTest(value=bad_value):
                if bad_value is None:
                    del self.info["ITSAppUsesNonExemptEncryption"]
                else:
                    self.info["ITSAppUsesNonExemptEncryption"] = bad_value
                result = self.verify()
                self.assertEqual(result.returncode, 1)
                self.assertIn("ITSAppUsesNonExemptEncryption", result.stderr)

    def test_archive_requires_compiled_icon_for_iphone_and_ipad(self):
        cases = {
            "missing catalog": None,
            "unreadable catalog": "not json",
            "iPhone only": [icon_rendition(Idiom="phone")],
            "iPad only": [icon_rendition(Idiom="pad")],
            "translucent": [
                icon_rendition(Idiom=idiom, Opaque=False) for idiom in ("phone", "pad")
            ],
            "undersized": [
                icon_rendition(Idiom=idiom, PixelWidth=512) for idiom in ("phone", "pad")
            ],
            "other asset": [
                icon_rendition(Idiom=idiom, Name="Logo") for idiom in ("phone", "pad")
            ],
        }
        for name, catalog in cases.items():
            with self.subTest(name):
                self.catalog = (
                    catalog if catalog is None or isinstance(catalog, str) else json.dumps(catalog)
                )
                result = self.verify()
                self.assertEqual(result.returncode, 1)
                self.assertIn("compiled Jester AppIcon", result.stderr)

    def test_distribution_requires_matching_client_id(self):
        client_id = "123456@jester-ios"
        result = self.verify(client_id)
        self.assertEqual(result.returncode, 1)
        self.assertIn("JesterOIDCClientID", result.stderr)
        self.assertNotIn(client_id, result.stderr)

        self.info["JesterOIDCClientID"] = client_id
        result = self.verify(client_id)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn(client_id, result.stdout)


if __name__ == "__main__":
    unittest.main()
