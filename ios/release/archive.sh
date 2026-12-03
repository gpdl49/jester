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

xcodebuild archive -project "$ios_dir/Jester.xcodeproj" -scheme Jester \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "${archive%.xcarchive}-DerivedData" -archivePath "$archive" \
  CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM="$team" \
  CURRENT_PROJECT_VERSION="$build" JESTER_OIDC_CLIENT_ID="$client_id" -quiet >&2

bash "$ios_dir/release/verify-archive.sh" "$archive" "$version" "$build"
