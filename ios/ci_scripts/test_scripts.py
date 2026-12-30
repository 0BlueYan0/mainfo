"""Tests of the scripts Xcode Cloud runs, with a stand-in for codesign."""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from test_check_ipa import Ipa

HERE = Path(__file__).resolve().parent
CODESIGN = """#!/bin/sh
for last; do :; done
case "$1 $last" in
  "--verify "*)
    # Without these two it would not look into the extension.
    case "$*" in *--deep*--strict*) exit "${BROKEN_SIGNATURE:-0}" ;; esac
    exit 1 ;;
  *.appex) cat "$SIGNED/$(basename "$last").entitlements" ;;
  *) cat "$SIGNED/app.entitlements" ;;
esac
"""


class ScriptTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        # Alone, as Xcode Cloud may leave out the rest of the repository.
        self.scripts = self.root / "ios/ci_scripts"
        shutil.copytree(HERE, self.scripts, ignore=shutil.ignore_patterns("test_*", "__pycache__"))
        tools = self.root / "tools"
        tools.mkdir()
        (tools / "codesign").write_text(CODESIGN)
        (tools / "codesign").chmod(0o755)
        self.signed = self.root / "signed for the store"
        self.signed.mkdir()
        self.ipa = Ipa()
        self.ipa.app_info["CFBundleVersion"] = self.ipa.notice_info["CFBundleVersion"] = "42"
        self.env = {
            "PATH": f"{tools}{os.pathsep}{os.environ['PATH']}",
            "SIGNED": str(self.signed),
            "CI_XCODEBUILD_ACTION": "archive",
            "CI_XCODEBUILD_EXIT_CODE": "0",
            "CI_BUILD_NUMBER": "42",
            "CI_BRANCH": "main",
            "CI_APP_STORE_SIGNED_APP_PATH": str(self.signed),
        }

    def run_script(self, name):
        return subprocess.run(
            [str(self.scripts / name)], env=self.env, cwd=self.root, capture_output=True, text=True)

    def check(self):
        self.ipa.write(self.signed)
        return self.run_script("ci_post_xcodebuild.sh")

    def assertFails(self, result, words):
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(words, result.stdout + result.stderr)

    def test_a_good_build_passes(self):
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("passes every check", result.stdout)

    def test_the_path_can_be_the_ipa_itself(self):
        self.env["CI_APP_STORE_SIGNED_APP_PATH"] += "/Mainfo.ipa"
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_a_problem_of_the_ipa_fails(self):
        self.ipa.app_info["MainfoPushEnvironment"] = ""
        self.assertFails(self.check(), "MainfoPushEnvironment is ''")

    def test_the_extension_is_looked_at_too(self):
        self.ipa.notice_entitlements["get-task-allow"] = True
        self.assertFails(self.check(), "get-task-allow of the notification extension")

    def test_every_extension_is_checked_with_its_own_entitlements(self):
        self.ipa.add_widget()
        self.ipa.widget_info["CFBundleVersion"] = "42"
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.ipa.widget_entitlements["get-task-allow"] = True
        self.assertFails(self.check(), "get-task-allow of the widget")

    def test_a_build_number_that_is_not_the_one_of_the_build(self):
        self.env["CI_BUILD_NUMBER"] = "43"
        self.assertFails(self.check(), "build number of the notification extension")

    def test_a_broken_signature_fails(self):
        self.env["BROKEN_SIGNATURE"] = "1"
        result = self.check()
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("passes every check", result.stdout)

    def test_another_branch_is_checked_and_then_fails(self):
        self.env["CI_BRANCH"] = "ci-ios"
        result = self.check()
        self.assertFails(result, "from main only, not from ci-ios")
        self.assertIn("passes every check", result.stdout)

    def test_no_branch_fails(self):
        del self.env["CI_BRANCH"]
        self.assertFails(self.check(), "not from no branch")

    def test_no_ipa_fails(self):
        self.assertFails(self.run_script("ci_post_xcodebuild.sh"), "expected one IPA")

    def test_two_ipas_fail(self):
        (self.signed / "Other.ipa").write_bytes(b"")
        self.assertFails(self.check(), "expected one IPA")

    def test_nothing_signed_for_testflight_fails(self):
        del self.env["CI_APP_STORE_SIGNED_APP_PATH"]
        self.assertFails(self.check(), "no build signed for TestFlight")

    def test_a_failed_archive_says_so(self):
        self.env["CI_XCODEBUILD_EXIT_CODE"] = "65"
        self.assertFails(self.check(), "xcodebuild failed")

    def test_other_actions_are_left_alone(self):
        config = self.root / "ios/Config/Mainfo.xcconfig"
        config.parent.mkdir()
        config.write_text("as it was")
        for action in ("build", "analyze", "build-for-testing", "test-without-building"):
            self.env["CI_XCODEBUILD_ACTION"] = action
            for script in ("ci_pre_xcodebuild.sh", "ci_post_xcodebuild.sh"):
                result = self.run_script(script)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(config.read_text(), "as it was")

    def test_an_archive_gets_its_number_and_apple(self):
        config = self.root / "ios/Config/Mainfo.xcconfig"
        config.parent.mkdir()
        shutil.copy(HERE.parent / "Config/Mainfo.xcconfig", config)

        def settings():
            lines = (line.partition("//")[0].partition("=") for line in config.read_text().splitlines())
            return {name.strip(): value.strip() for name, mark, value in lines if mark}

        before = settings()
        self.assertEqual(before["MAINFO_PUSH_ENVIRONMENT"], "")
        result = self.run_script("ci_pre_xcodebuild.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(
            settings(), {"CURRENT_PROJECT_VERSION": "42", "MAINFO_PUSH_ENVIRONMENT": "production"})
        # Nothing that every build needs may be lost.
        self.assertEqual(settings().keys(), before.keys())


if __name__ == "__main__":
    unittest.main()
