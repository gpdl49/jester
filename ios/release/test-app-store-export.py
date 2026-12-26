import os
from pathlib import Path
import subprocess
import unittest
import zipfile
from tempfile import TemporaryDirectory

RESOLVE = Path(__file__).with_name("resolve-app-store-ipa.sh")
VERIFY_EXPORT = Path(__file__).with_name("verify-app-store-export.sh")


class AppStoreExportTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.export_dir = self.root / "export"
        self.export_dir.mkdir()

    def resolve(self, path_value=None, *, unset=False):
        env = {**os.environ}
        env.pop("CI_APP_STORE_SIGNED_APP_PATH", None)
        if not unset:
            env["CI_APP_STORE_SIGNED_APP_PATH"] = (
                path_value if path_value is not None else str(self.export_dir)
            )
        return subprocess.run(
            ["bash", str(RESOLVE)],
            capture_output=True,
            text=True,
            env=env,
            check=False,
        )

    def make_ipa(self, name="Jester.ipa"):
        staging = self.root / f"staging-{name}"
        app = staging / "Payload" / "Jester.app"
        app.mkdir(parents=True)
        (app / "Info.plist").write_text("<?xml version='1.0' encoding='UTF-8'?><plist/>")
        ipa = self.export_dir / name
        with zipfile.ZipFile(ipa, "w") as archive:
            for path in staging.rglob("*"):
                if path.is_file():
                    archive.write(path, path.relative_to(staging))
        return ipa

    def test_resolve_rejects_missing_variable(self):
        result = self.resolve(unset=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("CI_APP_STORE_SIGNED_APP_PATH", result.stderr)

    def test_resolve_rejects_missing_path(self):
        result = self.resolve("/no/such/export")
        self.assertEqual(result.returncode, 1)
        self.assertIn("does not exist", result.stderr)

    def test_resolve_rejects_empty_directory(self):
        result = self.resolve()
        self.assertEqual(result.returncode, 1)
        self.assertIn("exactly one .ipa", result.stderr)

    def test_resolve_rejects_multiple_ipas(self):
        self.make_ipa("one.ipa")
        self.make_ipa("two.ipa")
        result = self.resolve()
        self.assertEqual(result.returncode, 1)
        self.assertIn("found 2", result.stderr)

    def test_resolve_accepts_directory_with_one_ipa(self):
        ipa = self.make_ipa()
        result = self.resolve()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), str(ipa))

    def test_resolve_accepts_ipa_path_directly(self):
        ipa = self.make_ipa()
        result = self.resolve(str(ipa))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), str(ipa))

    def test_verify_export_rejects_missing_app_store_export(self):
        env = {**os.environ}
        env.pop("CI_APP_STORE_SIGNED_APP_PATH", None)
        result = subprocess.run(
            ["bash", str(VERIFY_EXPORT), "0.1.0", "42"],
            capture_output=True,
            text=True,
            env=env,
            check=False,
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("CI_APP_STORE_SIGNED_APP_PATH", result.stderr)

    def test_verify_export_requires_jester_app_in_ipa(self):
        ipa = self.export_dir / "empty.ipa"
        with zipfile.ZipFile(ipa, "w") as archive:
            archive.writestr("Payload/Other.app/Info.plist", "x")
        env = {
            **os.environ,
            "CI_APP_STORE_SIGNED_APP_PATH": str(ipa),
            "IOS_DEVELOPMENT_TEAM": "",
            "IOS_OIDC_CLIENT_ID": "",
        }
        result = subprocess.run(
            ["bash", str(VERIFY_EXPORT), "0.1.0", "42"],
            capture_output=True,
            text=True,
            env=env,
            check=False,
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("Payload/Jester.app", result.stderr)


if __name__ == "__main__":
    unittest.main()