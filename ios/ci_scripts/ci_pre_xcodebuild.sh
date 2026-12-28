#!/bin/sh
# Xcode Cloud runs this before xcodebuild. Only an archive goes to TestFlight.
set -eu
cd "$(dirname "$0")"

[ "$CI_XCODEBUILD_ACTION" = archive ] || exit 0

cat > ../Config/Mainfo.xcconfig <<END
CURRENT_PROJECT_VERSION = $CI_BUILD_NUMBER
MAINFO_PUSH_ENVIRONMENT = production
END
echo "Build $CI_BUILD_NUMBER offers notifications through Apple"
