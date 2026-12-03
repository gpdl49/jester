import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
from tempfile import TemporaryDirectory
import unittest


VERIFY = Path(__file__).with_name("verify-archive.sh")
DRIVER = VERIFY.with_name("driver.sh")
MARKETING_VERSION = next(
    line.partition("=")[2].strip()
    for line in (DRIVER.parent.parent / "Version.xcconfig").read_text().splitlines()
    if line.startswith("MARKETING_VERSION ")
)
ICON = {"CFBundlePrimaryIcon": {"CFBundleIconName": "AppIcon"}}
# Stands in for `xcrun assetutil --info Assets.car` by printing the file.
FAKE_XCRUN = """#!/bin/sh
[ "$1" = assetutil ] && [ "$2" = --info ] && cat "$3"
"""
# Stands in for `codesign -d --entitlements - --xml BUNDLE` by printing a
# fixture; a bundle without one is unsigned.
FAKE_CODESIGN = """#!/bin/sh
[ "$1" = -d ] && [ "$5" != "" ] && [ -f "$5/entitlements.plist" ] && cat "$5/entitlements.plist"
"""
TEAM = "ABCDE12345"


def entitlements(identifier, groups=(f"{TEAM}.xyz.vidur.jester.shared",)):
    return plistlib.dumps(
        {
            "application-identifier": f"{TEAM}.{identifier}",
            "com.apple.developer.team-identifier": TEAM,
            "keychain-access-groups": list(groups),
        }
    )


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
        (self.bin / "codesign").write_text(FAKE_CODESIGN)
        (self.bin / "codesign").chmod(0o755)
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

        self.appex = self.app / "PlugIns/JesterShare.appex"
        self.appex.mkdir(parents=True)
        self.extension_info = {
            "DTSDKName": "iphoneos27.2",
            "CFBundleIdentifier": "xyz.vidur.jester.share",
            "CFBundleShortVersionString": "0.1.0",
            "CFBundleVersion": "42",
            "MinimumOSVersion": "17.0",
            "UIDeviceFamily": [1, 2],
            "JesterOIDCClientID": "",
            "NSExtension": {
                "NSExtensionPointIdentifier": "com.apple.share-services",
                "NSExtensionAttributes": {
                    "NSExtensionActivationRule": {
                        "NSExtensionActivationSupportsImageWithMaxCount": 10
                    }
                },
            },
        }

    def verify(self, client_id="", team="", ipa=False):
        (self.app / "Info.plist").write_bytes(plistlib.dumps(self.info))
        if self.appex.exists():
            (self.appex / "Info.plist").write_bytes(plistlib.dumps(self.extension_info))
        catalog = self.app / "Assets.car"
        catalog.unlink(missing_ok=True)
        if self.catalog is not None:
            catalog.write_text(self.catalog)
        command = (
            [str(DRIVER), "verify-ipa", str(self.app)] if ipa
            else ["bash", str(VERIFY), str(self.app), "0.1.0", "42"]
        )
        return subprocess.run(
            command,
            capture_output=True,
            text=True,
            env={
                **os.environ,
                "IOS_OIDC_CLIENT_ID": client_id,
                "IOS_DEVELOPMENT_TEAM": team,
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

    def test_share_extension_metadata_must_match_the_app(self):
        rule = {"NSExtensionActivationSupportsImageWithMaxCount": 10}
        for key, bad_value in {
            "DTSDKName": "iphoneos26.0",
            "CFBundleIdentifier": "xyz.vidur.other.share",
            "CFBundleShortVersionString": "0.0.1",
            "CFBundleVersion": "41",
            "MinimumOSVersion": "26.0",
            "UIDeviceFamily": [1],
            "JesterOIDCClientID": "fixture-client",
            "NSExtension": {
                "NSExtensionPointIdentifier": "com.apple.ui-services",
                "NSExtensionAttributes": {"NSExtensionActivationRule": rule},
            },
        }.items():
            with self.subTest(key=key):
                original = self.extension_info[key]
                self.extension_info[key] = bad_value
                result = self.verify()
                self.extension_info[key] = original
                self.assertEqual(result.returncode, 1)
                self.assertIn(f"JesterShare {key}", result.stderr)

        for bad_rule in ({**rule, "NSExtensionActivationSupportsWebURLWithMaxCount": 1}, {}):
            with self.subTest(rule=bad_rule):
                self.extension_info["NSExtension"]["NSExtensionAttributes"]["NSExtensionActivationRule"] = bad_rule
                result = self.verify()
                self.extension_info["NSExtension"]["NSExtensionAttributes"]["NSExtensionActivationRule"] = rule
                self.assertEqual(result.returncode, 1)
                self.assertIn("NSExtensionActivationRule", result.stderr)

    def test_archive_embeds_only_the_share_extension(self):
        (self.app / "PlugIns/Other.appex").mkdir()
        result = self.verify()
        self.assertEqual(result.returncode, 1)
        self.assertIn("JesterShare.appex", result.stderr)

        (self.app / "PlugIns/Other.appex").rmdir()
        shutil.rmtree(self.appex)
        result = self.verify()
        self.assertEqual(result.returncode, 1)
        self.assertIn("JesterShare.appex", result.stderr)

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
        self.assertEqual(result.returncode, 1)
        self.assertIn("JesterShare JesterOIDCClientID", result.stderr)
        self.assertNotIn(client_id, result.stderr)

        self.extension_info["JesterOIDCClientID"] = client_id
        result = self.verify(client_id)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn(client_id, result.stdout)

    def sign(self, app=None, appex=None):
        (self.app / "entitlements.plist").write_bytes(app or entitlements("xyz.vidur.jester"))
        (self.appex / "entitlements.plist").write_bytes(
            appex or entitlements("xyz.vidur.jester.share")
        )

    def test_distribution_archive_shares_the_keychain_group(self):
        self.sign()
        result = self.verify(team=TEAM)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Verified team-signed Jester 0.1.0 (42)", result.stdout)

    def test_exported_app_checks_both_entitlements_and_builds(self):
        client_id = "fixture-client"
        for info in (self.info, self.extension_info):
            info["CFBundleShortVersionString"] = MARKETING_VERSION
            info["JesterOIDCClientID"] = client_id
        self.sign()
        result = self.verify(client_id, TEAM, ipa=True)
        self.assertEqual(result.returncode, 0, result.stderr)

        result = self.verify(ipa=True)
        self.assertNotEqual(result.returncode, 0, result.stderr)

        self.extension_info["CFBundleVersion"] = "41"
        result = self.verify(client_id, TEAM, ipa=True)
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("JesterShare CFBundleVersion", result.stderr)
        self.extension_info["CFBundleVersion"] = "42"

        self.sign(appex=entitlements("xyz.vidur.jester.share", ()))
        result = self.verify(client_id, TEAM, ipa=True)
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("JesterShare.appex keychain-access-groups", result.stderr)

    def test_distribution_archive_must_be_signed(self):
        result = self.verify(team=TEAM)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Jester.app is not signed", result.stderr)

        (self.app / "entitlements.plist").write_bytes(entitlements("xyz.vidur.jester"))
        result = self.verify(team=TEAM)
        self.assertEqual(result.returncode, 1)
        self.assertIn("JesterShare.appex is not signed", result.stderr)

    def test_distribution_entitlements_must_match_each_bundle(self):
        cases = {
            "app identifier": (entitlements("xyz.vidur.other"), None, "Jester.app application-identifier"),
            "extension identifier": (None, entitlements("xyz.vidur.jester"), "JesterShare.appex application-identifier"),
            "missing group": (entitlements("xyz.vidur.jester", ()), None, "Jester.app keychain-access-groups"),
            "unexpanded prefix": (
                None,
                entitlements("xyz.vidur.jester.share", ("$(AppIdentifierPrefix)xyz.vidur.jester.shared",)),
                "JesterShare.appex keychain-access-groups",
            ),
            "extra group": (
                entitlements("xyz.vidur.jester", (f"{TEAM}.xyz.vidur.jester.shared", f"{TEAM}.other")),
                None,
                "Jester.app keychain-access-groups",
            ),
        }
        for name, (app, appex, message) in cases.items():
            with self.subTest(name):
                self.sign(app, appex)
                result = self.verify(team=TEAM)
                self.assertEqual(result.returncode, 1)
                self.assertIn(message, result.stderr)


if __name__ == "__main__":
    unittest.main()
