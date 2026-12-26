#!/bin/zsh
# Xcode Cloud: verify a successful archive with the same checks as the GitHub
# release driver before Xcode Cloud exports it. See docs/ios/xcode-cloud.md.
set -euo pipefail

[[ "${CI_XCODE_CLOUD:-}" == TRUE && "${CI_XCODEBUILD_ACTION:-}" == archive ]] || exit 0
# Xcode Cloud already fails the build when xcodebuild fails.
[[ "${CI_XCODEBUILD_EXIT_CODE:-1}" == 0 ]] || exit 0

source "${0:A:h}/team_id.sh"
resolve_team_id

ios_dir="$CI_PRIMARY_REPOSITORY_PATH/ios"
version=$(sed -nE 's/^MARKETING_VERSION[[:blank:]]*=[[:blank:]]*([0-9]+\.[0-9]+\.[0-9]+)[[:blank:]]*$/\1/p' "$ios_dir/Version.xcconfig")

python3 "$ios_dir/release/test-verify-archive.py"
IOS_DEVELOPMENT_TEAM="$team_id" IOS_OIDC_CLIENT_ID="$IOS_OIDC_CLIENT_ID" \
  bash "$ios_dir/release/verify-archive.sh" \
  "$CI_ARCHIVE_PATH/Products/Applications/Jester.app" "$version" "$CI_BUILD_NUMBER"
