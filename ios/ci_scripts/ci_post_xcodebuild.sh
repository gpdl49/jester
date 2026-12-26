#!/bin/zsh
# Xcode Cloud: after export, verify the team-signed App Store IPA. See docs/ios/xcode-cloud.md.
set -euo pipefail

[[ "${CI_XCODE_CLOUD:-}" == TRUE && "${CI_XCODEBUILD_ACTION:-}" == archive ]] || exit 0
# Xcode Cloud already fails the build when xcodebuild fails.
[[ "${CI_XCODEBUILD_EXIT_CODE:-1}" == 0 ]] || exit 0

ios_dir="$CI_PRIMARY_REPOSITORY_PATH/ios"
version=$(sed -nE 's/^MARKETING_VERSION[[:blank:]]*=[[:blank:]]*([0-9]+\.[0-9]+\.[0-9]+)[[:blank:]]*$/\1/p' "$ios_dir/Version.xcconfig")

python3 "$ios_dir/release/test-verify-archive.py"
python3 "$ios_dir/release/test-app-store-export.py"
IOS_DEVELOPMENT_TEAM=2J2LYH5QBS IOS_OIDC_CLIENT_ID="$IOS_OIDC_CLIENT_ID" \
  bash "$ios_dir/release/verify-app-store-export.sh" "$version" "$CI_BUILD_NUMBER"