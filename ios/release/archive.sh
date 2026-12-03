#!/usr/bin/env bash
set -euo pipefail

archive=${1:?Usage: archive.sh /path/to/Jester.xcarchive BUILD_NUMBER}
build=${2:?Supply a positive integer build number}
team=${IOS_DEVELOPMENT_TEAM:-}
client_id=${IOS_OIDC_CLIENT_ID:-}

if [[ ! "$build" =~ ^[1-9][0-9]*$ ]]; then
  echo "Expected a positive integer build number" >&2
  exit 1
fi

if [[ -n "$team" || -n "$client_id" ]]; then
  if [[ ! "$team" =~ ^[A-Z0-9]{10}$ || ! "$client_id" =~ ^[A-Za-z0-9._@-]+$ ]]; then
    echo "Expected an Apple team ID and a public OIDC client ID for distribution" >&2
    exit 1
  fi
fi

ios_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
version=$(sed -nE 's/^MARKETING_VERSION[[:blank:]]*=[[:blank:]]*([0-9]+\.[0-9]+\.[0-9]+)[[:blank:]]*$/\1/p' "$ios_dir/Version.xcconfig")
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Expected one major.minor.patch marketing version in ios/Version.xcconfig" >&2
  exit 1
fi

# Verification archives are unsigned. Distribution archives are signed with
# the team so the Keychain group shared by the app and its share extension is
# recorded in each signature; export re-signs from those entitlements and
# drops any that an unsigned archive never declared.
signing=(CODE_SIGNING_ALLOWED=NO)
if [[ -n "$team" ]]; then
  : "${ASC_KEY_PATH:?Set ASC_KEY_PATH to the App Store Connect API key file for distribution}"
  : "${ASC_KEY_ID:?Set ASC_KEY_ID for distribution}"
  : "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID for distribution}"
  signing=(CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates
    -authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID"
    -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

xcodebuild archive -project "$ios_dir/Jester.xcodeproj" -scheme Jester \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "${archive%.xcarchive}-DerivedData" -archivePath "$archive" \
  "${signing[@]}" DEVELOPMENT_TEAM="$team" \
  CURRENT_PROJECT_VERSION="$build" JESTER_OIDC_CLIENT_ID="$client_id" -quiet >&2

bash "$ios_dir/release/verify-archive.sh" "$archive" "$version" "$build"
