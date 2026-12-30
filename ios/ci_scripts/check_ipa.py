#!/usr/bin/env python3
"""Checks a signed IPA before it is uploaded, and lists everything that is wrong with it at once.

A build number that reached App Store Connect cannot be used again, and neither can a mistake be
taken back from the testers, so nothing is uploaded unless all of this holds.
"""

import argparse
import plistlib
import re
import sys
import zipfile
from pathlib import Path
from typing import NamedTuple

APP_ID = "app.ccysoft.mainfo"
NOTICE_ID = "app.ccysoft.mainfo.notice"
WIDGET_ID = "app.ccysoft.mainfo.widget"
# Has the keys of the notifications, and is all the notification extension may read of the app.
SHARED_GROUP = "app.ccysoft.mainfo.shared"
# Has a copy of the servers with their tokens, and is all the widget may read of the app.
SERVERS_GROUP = "app.ccysoft.mainfo.servers"


# Without the first every death and advancement silently stays in English, and without the others
# everything else does.
TABLES = [
    "game-text.zh-Hant.json", "en.lproj/Localizable.strings", "zh-Hant.lproj/Localizable.strings"]


class Extension(NamedTuple):
    owner: str
    identifier: str
    groups: list
    # Whether Apple has to reach it by itself, and not only the app it is in.
    pushed: bool
    # What it needs of its own, as an extension cannot use what is in the app.
    tables: list


# By the name in PlugIns, after which the file with its entitlements is called too.
EXTENSIONS = {
    "MainfoNotice.appex": Extension(
        "notification extension", NOTICE_ID, [NOTICE_ID, SHARED_GROUP], False, []),
    "MainfoWidget.appex": Extension(
        "widget", WIDGET_ID, [WIDGET_ID, SERVERS_GROUP], True, TABLES),
}
# The same names "Package the IPA" of the ios workflow looks for.
TEST_DATA = re.compile(r"/samples/|stream\.txt|event-[a-z-]+\.json")
APP_ROOT = re.compile(r"Payload/[^/]+\.app/")


def read_plist(data):
    value = plistlib.loads(data)
    if not isinstance(value, dict):
        raise ValueError("not a dictionary")
    return value


def manifest_problem(data, owner):
    """What is wrong with a privacy manifest, None if App Store Connect can use it."""
    if data is None:
        return f"the {owner} has no PrivacyInfo.xcprivacy"
    try:
        manifest = read_plist(data)
    except Exception as error:  # plistlib raises different ones for XML and binary files
        return f"the PrivacyInfo.xcprivacy of the {owner} cannot be read: {error}"
    if "NSPrivacyAccessedAPITypes" not in manifest:
        return f"the PrivacyInfo.xcprivacy of the {owner} has no NSPrivacyAccessedAPITypes"
    return None


def groups(entitlements):
    """The Keychain groups in order, without the prefix of the team."""
    return [g.partition(".")[2] for g in entitlements.get("keychain-access-groups", [])]


def check(ipa, app_entitlements, extension_entitlements, build_number):
    """Returns the problems, an empty list if the IPA may be uploaded."""
    with zipfile.ZipFile(ipa) as z:
        names = z.namelist()
        roots = sorted({m.group(0) for m in map(APP_ROOT.match, names) if m})
        if len(roots) != 1:
            return [f"expected one app in Payload, found {len(roots)}"]
        app = roots[0]
        info = read_plist(z.read(app + "Info.plist"))
        extension_info = re.compile(re.escape(app) + r"PlugIns/([^/]+\.appex)/Info\.plist")
        extensions = {
            m.group(1): read_plist(z.read(m.group(0)))
            for m in map(extension_info.fullmatch, names)
            if m
        }
        inside = re.compile(re.escape(app) + r"(.*\.appex)/")
        folders = {m.group(1) for m in map(inside.match, names) if m}
        roots = {"app": app, **{name: f"{app}PlugIns/{name}/" for name in extensions}}
        manifests = {
            name: z.read(root + "PrivacyInfo.xcprivacy")
            for name, root in roots.items()
            if root + "PrivacyInfo.xcprivacy" in names
        }

    problems = []
    if info.get("CFBundleIdentifier") != APP_ID:
        problems.append(f"the app identifier is {info.get('CFBundleIdentifier')!r}, not {APP_ID}")

    # Built for the iPad too, App Store Connect wants every orientation.
    if info.get("UIDeviceFamily") != [1]:
        problems.append(f"the app is for the device families {info.get('UIDeviceFamily')}, not [1]")

    # Wherever it is and even if it does not say what it is, as nobody would check it.
    for folder in sorted(folders - {f"PlugIns/{name}" for name in extensions if name in EXTENSIONS}):
        problems.append(f"unknown extension {folder}")
    present = {name: known for name, known in EXTENSIONS.items() if name in extensions}
    for name, known in EXTENSIONS.items():
        if name not in present:
            problems.append(f"there is no {known.owner} {known.identifier} in PlugIns")
        elif extensions[name].get("CFBundleIdentifier") != known.identifier:
            problems.append(
                f"the identifier of the {known.owner} is "
                f"{extensions[name].get('CFBundleIdentifier')!r}, not {known.identifier}")

    with open(app_entitlements, "rb") as file:
        signed = read_plist(file.read())
    if signed.get("aps-environment") != "production":
        problems.append(
            f"aps-environment of the app is {signed.get('aps-environment')!r}, not 'production'")
    if signed.get("get-task-allow"):
        problems.append("get-task-allow of the app is true, so it was signed for development")
    # The app does not look at how it was signed, only at this.
    if info.get("MainfoPushEnvironment") != "production":
        problems.append(
            f"MainfoPushEnvironment is {info.get('MainfoPushEnvironment')!r}, not 'production'")
    # Everything the app does not place goes to the first group, the tokens of the servers too.
    if groups(signed) != [APP_ID, SHARED_GROUP, SERVERS_GROUP]:
        problems.append(f"the Keychain groups of the app are {groups(signed)}")

    entitlements = {Path(path).name: path for path in extension_entitlements}
    for name, known in present.items():
        path = entitlements.get(name + ".entitlements")
        if path is None:
            problems.append(f"the entitlements of the {known.owner} were not read")
            continue
        with open(path, "rb") as file:
            signed = read_plist(file.read())
        if signed.get("get-task-allow"):
            problems.append(f"get-task-allow of the {known.owner} is true")
        if known.pushed and signed.get("aps-environment") != "production":
            problems.append(
                f"aps-environment of the {known.owner} is {signed.get('aps-environment')!r}, "
                "not 'production'")
        if groups(signed) != known.groups:
            problems.append(f"the Keychain groups of the {known.owner} are {groups(signed)}")

    for name, owner in (("app", "app"), *((name, known.owner) for name, known in present.items())):
        problem = manifest_problem(manifests.get(name), owner)
        if problem:
            problems.append(problem)

    primary = info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {})
    if not primary.get("CFBundleIconName") or app + "Assets.car" not in names:
        problems.append("the app has no icon (CFBundleIconName and Assets.car)")

    if info.get("CFBundleVersion") != build_number:
        problems.append(
            f"the build number of the app is {info.get('CFBundleVersion')!r}, not {build_number!r}")
    for name, known in present.items():
        if extensions[name].get("CFBundleVersion") != build_number:
            problems.append(
                f"the build number of the {known.owner} is "
                f"{extensions[name].get('CFBundleVersion')!r}, not {build_number!r}")

    test_data = [name for name in names if TEST_DATA.search(name)]
    if test_data:
        problems.append(f"the build contains test data: {', '.join(test_data[:5])}")
    for owner, root, tables in (
            ("app", app, TABLES),
            *((known.owner, roots[name], known.tables) for name, known in present.items())):
        problems += [f"the {owner} lacks {table}" for table in tables if root + table not in names]

    # Without the key App Store Connect holds the build back until somebody answers by hand.
    if info.get("ITSAppUsesNonExemptEncryption") is not False:
        problems.append("ITSAppUsesNonExemptEncryption is not false in the Info.plist of the app")
    return problems


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa")
    parser.add_argument("--app-entitlements", required=True)
    parser.add_argument("--extension-entitlements", action="append", default=[])
    parser.add_argument("--build-number", required=True)
    args = parser.parse_args()
    problems = check(
        args.ipa, args.app_entitlements, args.extension_entitlements, args.build_number)
    for problem in problems:
        print(f"::error::{problem}")
    if problems:
        print(f"{len(problems)} problem(s), nothing is uploaded")
        return 1
    print("the IPA passes every check")
    return 0


if __name__ == "__main__":
    sys.exit(main())
