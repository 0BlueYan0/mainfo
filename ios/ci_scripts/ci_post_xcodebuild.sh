#!/bin/sh
# Xcode Cloud runs this after xcodebuild, also when that failed. A failure here fails the build.
# The rest of the repository may be missing by now, so what this needs is in this folder.
set -eu
cd "$(dirname "$0")"

[ "$CI_XCODEBUILD_ACTION" = archive ] || exit 0
if [ "$CI_XCODEBUILD_EXIT_CODE" != 0 ]; then
  echo "error: xcodebuild failed, there is nothing to check"
  exit 1
fi

# Not deleted by a trap: in the sh of macOS that turns the failure of an unset variable into a 0.
work=$(mktemp -d)

# Apple does not say whether the path is the IPA or the folder it is in.
find "${CI_APP_STORE_SIGNED_APP_PATH:?there is no build signed for TestFlight}" \
  -type f -name '*.ipa' > "$work/found"
if [ "$(wc -l < "$work/found")" -ne 1 ]; then
  echo "error: expected one IPA in $CI_APP_STORE_SIGNED_APP_PATH, found:"
  cat "$work/found"
  exit 1
fi
ipa=$(cat "$work/found")

unzip -q "$ipa" -d "$work/unpacked"
app="$work/unpacked/Payload/Mainfo.app"
codesign --verify --deep --strict "$app"
codesign -d --entitlements - --xml "$app" > "$work/app.entitlements"
set -- --app-entitlements "$work/app.entitlements"
for extension in "$app"/PlugIns/*.appex; do
  [ -d "$extension" ] || continue
  file="$work/$(basename "$extension").entitlements"
  codesign -d --entitlements - --xml "$extension" > "$file"
  set -- "$@" --extension-entitlements "$file"
done
python3 -B check_ipa.py "$ipa" "$@" --build-number "$CI_BUILD_NUMBER"

# Last, so that a build of another branch still tells whether it would have passed.
if [ "${CI_BRANCH:-}" != main ]; then
  echo "error: builds for testers come from main only, not from ${CI_BRANCH:-no branch}"
  exit 1
fi
