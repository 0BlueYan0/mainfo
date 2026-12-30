"""Tests of the checks an IPA passes before it is uploaded to App Store Connect."""

import os
import plistlib
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import check_ipa  # noqa: E402

BUILD = "12.1"
APP = "Payload/Mainfo.app/"
NOTICE = APP + "PlugIns/MainfoNotice.appex/"
WIDGET = APP + "PlugIns/MainfoWidget.appex/"

MANIFEST = plistlib.dumps({"NSPrivacyAccessedAPITypes": []})
TABLES = [
    "game-text.zh-Hant.json", "en.lproj/Localizable.strings", "zh-Hant.lproj/Localizable.strings"]


def good_app_info():
    return {
        "CFBundleIdentifier": "app.ccysoft.mainfo",
        "CFBundleVersion": BUILD,
        "ITSAppUsesNonExemptEncryption": False,
        "MainfoPushEnvironment": "production",
        "UIDeviceFamily": [1],
        "CFBundleIcons": {"CFBundlePrimaryIcon": {"CFBundleIconName": "AppIcon"}},
    }


def good_notice_info():
    return {"CFBundleIdentifier": "app.ccysoft.mainfo.notice", "CFBundleVersion": BUILD}


def good_widget_info():
    return {"CFBundleIdentifier": "app.ccysoft.mainfo.widget", "CFBundleVersion": BUILD}


class Ipa:
    """A signed IPA that passes every check, for a test to break in one place."""

    def __init__(self):
        self.app_info = good_app_info()
        self.notice_info = good_notice_info()
        self.widget_info = good_widget_info()
        self.files = {
            APP + "PrivacyInfo.xcprivacy": MANIFEST,
            APP + "Assets.car": b"x",
            NOTICE + "PrivacyInfo.xcprivacy": MANIFEST,
            WIDGET + "PrivacyInfo.xcprivacy": MANIFEST,
            **{bundle + table: b"{}" for bundle in (APP, WIDGET) for table in TABLES},
        }
        self.app_entitlements = {
            "aps-environment": "production",
            "get-task-allow": False,
            "keychain-access-groups": [
                "TEAM.app.ccysoft.mainfo", "TEAM.app.ccysoft.mainfo.shared",
                "TEAM.app.ccysoft.mainfo.servers"],
        }
        self.notice_entitlements = {
            "get-task-allow": False,
            "keychain-access-groups": [
                "TEAM.app.ccysoft.mainfo.notice", "TEAM.app.ccysoft.mainfo.shared"],
        }
        self.widget_entitlements = {
            "aps-environment": "production",
            "get-task-allow": False,
            "keychain-access-groups": [
                "TEAM.app.ccysoft.mainfo.widget", "TEAM.app.ccysoft.mainfo.servers"],
        }

    def drop_notice(self):
        self.notice_info = None
        self.notice_entitlements = None
        self.files = {k: v for k, v in self.files.items() if not k.startswith(NOTICE)}

    def drop_widget(self):
        self.widget_info = None
        self.widget_entitlements = None
        self.files = {k: v for k, v in self.files.items() if not k.startswith(WIDGET)}

    def write(self, folder):
        ipa = folder / "Mainfo.ipa"
        with zipfile.ZipFile(ipa, "w") as z:
            if self.app_info is not None:
                z.writestr(APP + "Info.plist", plistlib.dumps(self.app_info, fmt=plistlib.FMT_BINARY))
            if self.notice_info is not None:
                z.writestr(NOTICE + "Info.plist", plistlib.dumps(self.notice_info))
            if self.widget_info is not None:
                z.writestr(WIDGET + "Info.plist", plistlib.dumps(self.widget_info))
            for name, data in self.files.items():
                z.writestr(name, data)
        app = folder / "app.entitlements"
        app.write_bytes(plistlib.dumps(self.app_entitlements))
        extensions = []
        signed = {"MainfoNotice": self.notice_entitlements, "MainfoWidget": self.widget_entitlements}
        for name, entitlements in signed.items():
            if entitlements is not None:
                extensions.append(folder / f"{name}.appex.entitlements")
                extensions[-1].write_bytes(plistlib.dumps(entitlements))
        return ipa, app, extensions


class CheckTests(unittest.TestCase):
    def setUp(self):
        self.ipa = Ipa()
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)

    def problems(self):
        ipa, app, extensions = self.ipa.write(self.folder)
        return check_ipa.check(ipa, app, extensions, BUILD)

    def assertOnly(self, *fragments):
        found = self.problems()
        self.assertEqual(len(found), len(fragments), found)
        for fragment, problem in zip(fragments, found):
            self.assertIn(fragment, problem)

    def test_a_complete_ipa_passes(self):
        self.assertEqual(self.problems(), [])

    def test_the_identifier_of_the_app(self):
        self.ipa.app_info["CFBundleIdentifier"] = "app.ccysoft.other"
        self.assertOnly("app identifier")

    def test_an_app_for_the_ipad_too(self):
        self.ipa.app_info["UIDeviceFamily"] = [1, 2]
        self.assertOnly("device families")

    def test_a_missing_notice_extension_is_named(self):
        self.ipa.drop_notice()
        self.assertOnly("no notification extension app.ccysoft.mainfo.notice")

    def test_the_identifier_of_the_extension(self):
        self.ipa.notice_info["CFBundleIdentifier"] = "app.ccysoft.mainfo.other"
        self.assertOnly("identifier of the notification extension is 'app.ccysoft.mainfo.other'")

    def test_a_missing_widget_is_named(self):
        self.ipa.drop_widget()
        self.assertOnly("no widget app.ccysoft.mainfo.widget")

    def test_the_identifier_of_the_widget(self):
        self.ipa.widget_info["CFBundleIdentifier"] = "app.ccysoft.mainfo.other"
        self.assertOnly("identifier of the widget is 'app.ccysoft.mainfo.other'")

    def test_an_extension_nobody_knows(self):
        self.ipa.files[APP + "PlugIns/Other.appex/Info.plist"] = plistlib.dumps(good_notice_info())
        self.assertOnly("unknown extension PlugIns/Other.appex")

    def test_an_extension_in_another_folder(self):
        self.ipa.files[APP + "Extensions/MainfoWidget.appex/Info.plist"] = MANIFEST
        self.assertOnly("unknown extension Extensions/MainfoWidget.appex")

    def test_an_extension_that_does_not_say_what_it_is(self):
        self.ipa.drop_widget()
        self.ipa.files[WIDGET + "MainfoWidget"] = b"x"
        self.assertOnly("unknown extension PlugIns/MainfoWidget.appex", "no widget")

    def test_the_app_has_to_know_that_it_can_be_reached(self):
        for value in ("", "sandbox", None):
            self.ipa.app_info["MainfoPushEnvironment"] = value
            if value is None:
                del self.ipa.app_info["MainfoPushEnvironment"]
            self.assertOnly("MainfoPushEnvironment")

    def test_tokens_would_go_to_a_shared_group(self):
        self.ipa.app_entitlements["keychain-access-groups"].reverse()
        self.assertOnly("Keychain groups of the app")
        del self.ipa.app_entitlements["keychain-access-groups"]
        self.assertOnly("Keychain groups of the app")

    def test_an_app_that_cannot_give_a_widget_the_servers(self):
        self.ipa.app_entitlements["keychain-access-groups"].pop()
        self.assertOnly("Keychain groups of the app")

    def test_the_extension_must_not_read_the_tokens(self):
        groups = self.ipa.notice_entitlements["keychain-access-groups"]
        for one_more in ("TEAM.app.ccysoft.mainfo", "TEAM.app.ccysoft.mainfo.servers"):
            self.ipa.notice_entitlements["keychain-access-groups"] = groups + [one_more]
            self.assertOnly("Keychain groups of the notification extension")
        self.ipa.notice_entitlements["keychain-access-groups"] = groups[:1]
        self.assertOnly("Keychain groups of the notification extension")

    def test_the_widget_reads_the_servers_and_nothing_else(self):
        groups = self.ipa.widget_entitlements["keychain-access-groups"]
        for one_more in ("TEAM.app.ccysoft.mainfo", "TEAM.app.ccysoft.mainfo.shared"):
            self.ipa.widget_entitlements["keychain-access-groups"] = groups + [one_more]
            self.assertOnly("Keychain groups of the widget")
        self.ipa.widget_entitlements["keychain-access-groups"] = groups[:1]
        self.assertOnly("Keychain groups of the widget")

    def test_the_groups_belong_to_one_extension(self):
        ipa = self.ipa
        ipa.notice_entitlements, ipa.widget_entitlements = (
            ipa.widget_entitlements, ipa.notice_entitlements)
        self.assertOnly(
            "Keychain groups of the notification extension", "aps-environment of the widget",
            "Keychain groups of the widget")

    def test_the_push_environment_has_to_be_production(self):
        self.ipa.app_entitlements["aps-environment"] = "development"
        self.assertOnly("aps-environment of the app is 'development'")

    def test_a_missing_push_environment(self):
        del self.ipa.app_entitlements["aps-environment"]
        self.assertOnly("aps-environment of the app is None")

    def test_the_widget_is_reached_by_apple_too(self):
        self.ipa.widget_entitlements["aps-environment"] = "development"
        self.assertOnly("aps-environment of the widget is 'development'")
        del self.ipa.widget_entitlements["aps-environment"]
        self.assertOnly("aps-environment of the widget is None")

    def test_a_debuggable_app(self):
        self.ipa.app_entitlements["get-task-allow"] = True
        self.assertOnly("get-task-allow")

    def test_a_debuggable_extension(self):
        self.ipa.notice_entitlements["get-task-allow"] = True
        self.assertOnly("get-task-allow of the notification extension")

    def test_a_debuggable_widget(self):
        self.ipa.widget_entitlements["get-task-allow"] = True
        self.assertOnly("get-task-allow of the widget")

    def test_an_extension_nobody_read_the_entitlements_of(self):
        self.ipa.notice_entitlements = None
        self.assertOnly("entitlements of the notification extension were not read")

    def test_a_widget_nobody_read_the_entitlements_of(self):
        self.ipa.widget_entitlements = None
        self.assertOnly("entitlements of the widget were not read")

    def test_an_app_without_privacy_manifest(self):
        del self.ipa.files[APP + "PrivacyInfo.xcprivacy"]
        self.assertOnly("app has no PrivacyInfo.xcprivacy")

    def test_an_extension_without_privacy_manifest(self):
        del self.ipa.files[NOTICE + "PrivacyInfo.xcprivacy"]
        self.assertOnly("notification extension has no PrivacyInfo.xcprivacy")

    def test_a_widget_without_privacy_manifest(self):
        del self.ipa.files[WIDGET + "PrivacyInfo.xcprivacy"]
        self.assertOnly("widget has no PrivacyInfo.xcprivacy")

    def test_a_privacy_manifest_of_the_app_that_cannot_be_read(self):
        self.ipa.files[APP + "PrivacyInfo.xcprivacy"] = b"broken"
        self.assertOnly("PrivacyInfo.xcprivacy of the app cannot be read")

    def test_a_privacy_manifest_of_the_extension_that_is_cut_off(self):
        self.ipa.files[NOTICE + "PrivacyInfo.xcprivacy"] = MANIFEST[:-20]
        self.assertOnly("PrivacyInfo.xcprivacy of the notification extension cannot be read")

    def test_a_privacy_manifest_of_the_app_without_the_reasons(self):
        self.ipa.files[APP + "PrivacyInfo.xcprivacy"] = plistlib.dumps({})
        self.assertOnly("PrivacyInfo.xcprivacy of the app has no NSPrivacyAccessedAPITypes")

    def test_a_privacy_manifest_of_the_extension_without_the_reasons(self):
        self.ipa.files[NOTICE + "PrivacyInfo.xcprivacy"] = plistlib.dumps({})
        self.assertOnly("PrivacyInfo.xcprivacy of the notification extension has no NSPrivacyAccessedAPITypes")

    def test_an_app_without_icon_name(self):
        del self.ipa.app_info["CFBundleIcons"]
        self.assertOnly("icon")

    def test_an_app_without_compiled_assets(self):
        del self.ipa.files[APP + "Assets.car"]
        self.assertOnly("icon")

    def test_the_build_number_of_the_app(self):
        self.ipa.app_info["CFBundleVersion"] = "1"
        self.assertOnly("build number of the app")

    def test_the_build_number_of_the_extension(self):
        self.ipa.notice_info["CFBundleVersion"] = "1"
        self.assertOnly("build number of the notification extension")

    def test_the_build_number_of_the_widget(self):
        self.ipa.widget_info["CFBundleVersion"] = "1"
        self.assertOnly("build number of the widget")

    def test_the_samples_folder(self):
        self.ipa.files[APP + "samples/quests.json"] = b"x"
        self.assertOnly("test data")

    def test_a_loose_stream_file(self):
        self.ipa.files[APP + "stream.txt"] = b"x"
        self.assertOnly("test data")

    def test_a_loose_event_sample(self):
        self.ipa.files[APP + "event-join.json"] = b"x"
        self.assertOnly("test data")

    def test_every_table_of_the_app_and_of_the_widget(self):
        for bundle, owner in ((APP, "app"), (WIDGET, "widget")):
            for table in TABLES:
                data = self.ipa.files.pop(bundle + table)
                self.assertOnly(f"the {owner} lacks {table}")
                self.ipa.files[bundle + table] = data

    def test_no_word_on_encryption(self):
        del self.ipa.app_info["ITSAppUsesNonExemptEncryption"]
        self.assertOnly("ITSAppUsesNonExemptEncryption")

    def test_encryption_declared_as_not_exempt(self):
        self.ipa.app_info["ITSAppUsesNonExemptEncryption"] = True
        self.assertOnly("ITSAppUsesNonExemptEncryption")

    def test_every_problem_is_listed_at_once(self):
        self.ipa.drop_notice()
        del self.ipa.app_entitlements["aps-environment"]
        self.assertOnly("no notification extension", "aps-environment")

    def test_an_ipa_without_app(self):
        self.ipa.app_info = None
        self.ipa.files = {}
        self.ipa.drop_notice()
        self.ipa.drop_widget()
        self.assertOnly("Payload")

    def run_script(self):
        ipa, app, extensions = self.ipa.write(self.folder)
        command = [sys.executable, str(HERE / "check_ipa.py"), str(ipa), "--build-number", BUILD]
        command += ["--app-entitlements", str(app)]
        for extension in extensions:
            command += ["--extension-entitlements", str(extension)]
        return subprocess.run(command, capture_output=True, text=True)

    def test_the_script_succeeds_on_a_complete_ipa(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_the_script_fails_and_prints_the_problems(self):
        self.ipa.drop_notice()
        result = self.run_script()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("no notification extension", result.stdout)


@unittest.skipUnless(os.environ.get("MAINFO_REAL_IPA"), "needs the unsigned IPA of a CI build")
class RealBuildTests(CheckTests):
    """The same tests on a real build, completed with what it does not have yet."""

    def setUp(self):
        super().setUp()
        with zipfile.ZipFile(os.environ["MAINFO_REAL_IPA"]) as z:
            real = {n: z.read(n) for n in z.namelist() if not n.endswith("/")}
        info = plistlib.loads(real.pop(APP + "Info.plist"))
        info.update(good_app_info())
        self.ipa.app_info = info
        self.ipa.files = {**real, **self.ipa.files}

    def test_an_ipa_without_app(self):
        self.skipTest("there is no real build without an app")


if __name__ == "__main__":
    unittest.main()
