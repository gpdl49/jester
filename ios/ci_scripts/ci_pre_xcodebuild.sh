#!/bin/zsh
# Xcode Cloud: prepare a distribution archive. Other actions (build, test)
# use the checked-in settings unchanged. See docs/ios/xcode-cloud.md.
set -euo pipefail

[[ "${CI_XCODE_CLOUD:-}" == TRUE && "${CI_XCODEBUILD_ACTION:-}" == archive ]] || exit 0

# Xcode Cloud build numbers start at 1000 so they never collide with builds
# 1-999 uploaded by the GitHub fallback (its workflow run number).
min_build=1000
if [[ ! "${CI_BUILD_NUMBER:-}" =~ '^[1-9][0-9]*$' ]] || (( CI_BUILD_NUMBER < min_build )); then
  echo "error: Set the next Xcode Cloud build number to $min_build or higher in App Store Connect (Xcode Cloud > Settings > Build Number)." >&2
  exit 1
fi
if [[ ! "${CI_TEAM_ID:-}" =~ '^[A-Z0-9]{10}$' ]]; then
  echo "error: Xcode Cloud did not provide an Apple team ID." >&2
  exit 1
fi
# The public Zitadel client ID of the jester-ios app; not a secret. Set it in
# the workflow's Environment section.
if [[ ! "${IOS_OIDC_CLIENT_ID:-}" =~ '^[A-Za-z0-9._@-]+$' ]]; then
  echo "error: Set the IOS_OIDC_CLIENT_ID environment variable in the Xcode Cloud workflow." >&2
  exit 1
fi

# Version.xcconfig is the base configuration of both app targets; later
# assignments win. The clone is discarded after the build.
xcconfig="$CI_PRIMARY_REPOSITORY_PATH/ios/Version.xcconfig"
printf '\n// Added by ci_scripts/ci_pre_xcodebuild.sh for Xcode Cloud build %s\nCURRENT_PROJECT_VERSION = %s\nDEVELOPMENT_TEAM = %s\nJESTER_OIDC_CLIENT_ID = %s\n' \
  "$CI_BUILD_NUMBER" "$CI_BUILD_NUMBER" "$CI_TEAM_ID" "$IOS_OIDC_CLIENT_ID" >>"$xcconfig"
echo "Prepared archive build $CI_BUILD_NUMBER for team $CI_TEAM_ID."
