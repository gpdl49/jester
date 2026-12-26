#!/usr/bin/env python3
"""Fixture tests for the Apple team ID used by ios/ci_scripts. Needs zsh."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent.parent / "ci_scripts"
BUILD_URL = "https://appstoreconnect.apple.com/teams/URLTEAM123/apps/1/ci/builds/2"


class TeamIDTests(unittest.TestCase):
    def run_scripts(self, expected, **env):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            xcconfig = root / "ios/Version.xcconfig"
            xcconfig.parent.mkdir()
            xcconfig.write_text("MARKETING_VERSION = 1.0.0\n")
            # Stand-ins for the post-build script's commands: python3 does
            # nothing and bash reports the team it was handed.
            for name, body in (("python3", ""), ("bash", 'echo "verify team=$IOS_DEVELOPMENT_TEAM"')):
                stub = root / name
                stub.write_text(f"#!/bin/sh\n{body}\n")
                stub.chmod(0o755)
            env = {
                "PATH": f"{root}:{os.environ['PATH']}",
                "ZDOTDIR": temp,
                "CI_XCODE_CLOUD": "TRUE",
                "CI_XCODEBUILD_ACTION": "archive",
                "CI_XCODEBUILD_EXIT_CODE": "0",
                "CI_BUILD_NUMBER": "1000",
                "CI_PRIMARY_REPOSITORY_PATH": temp,
                "CI_ARCHIVE_PATH": f"{temp}/Jester.xcarchive",
                "IOS_OIDC_CLIENT_ID": "fake-client-id",
                **env,
            }
            output = {}
            for name in ("ci_pre_xcodebuild.sh", "ci_post_xcodebuild.sh"):
                result = subprocess.run(
                    ["zsh", SCRIPTS / name], env=env, capture_output=True, text=True
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"using Apple team {expected}.", result.stdout)
                output[name] = result.stdout
            self.assertIn(f"DEVELOPMENT_TEAM = {expected}\n", xcconfig.read_text())
            self.assertIn(f"verify team={expected}\n", output["ci_post_xcodebuild.sh"])

    def test_valid_team_id(self):
        self.run_scripts("ENVTEAM123", CI_TEAM_ID=" ENVTEAM123\n", CI_BUILD_URL=BUILD_URL)

    def test_empty_team_id_uses_build_url(self):
        self.run_scripts("URLTEAM123", CI_TEAM_ID="", CI_BUILD_URL=BUILD_URL)

    def test_empty_team_id_without_url_uses_jester_team(self):
        self.run_scripts("2J2LYH5QBS", CI_TEAM_ID="")


if __name__ == "__main__":
    unittest.main()
