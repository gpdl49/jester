#!/usr/bin/env bash
set -euo pipefail

archive=${1:?Usage: verify-archive.sh ARCHIVE MARKETING_VERSION BUILD_NUMBER}
version=${2:?Supply the expected marketing version}
build=${3:?Supply the expected build number}
client_id=${IOS_OIDC_CLIENT_ID:-}
app="$archive/Products/Applications/Jester.app"
info="$app/Info.plist"

check_field() {
  local key=$1 type=$2 format=$3 expected=$4 actual
  if ! actual=$(plutil -extract "$key" "$format" -expect "$type" -o - "$info" 2>/dev/null) ||
    [[ "$actual" != "$expected" ]]; then
    printf 'Archive check failed for %s\n' "$key" >&2
    exit 1
  fi
}

check_field DTSDKName string raw iphoneos27.2
check_field CFBundleIdentifier string raw xyz.vidur.jester
check_field CFBundleDisplayName string raw Jester
check_field CFBundleShortVersionString string raw "$version"
check_field CFBundleVersion string raw "$build"
check_field MinimumOSVersion string raw 17.0
check_field UIDeviceFamily array json '[1,2]'
check_field JesterOIDCClientID string raw "$client_id"

if [[ -n "$client_id" ]]; then
  check_field CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName string raw AppIcon
  if [[ ! -s "$app/Assets.car" ]]; then
    echo "Archive is missing the compiled Jester AppIcon" >&2
    exit 1
  fi
  if ! plutil -extract ITSAppUsesNonExemptEncryption raw -expect bool -o - "$info" >/dev/null 2>&1; then
    echo "Archive is missing the reviewed export compliance declaration" >&2
    exit 1
  fi
fi

printf 'Verified unsigned Jester %s (%s) with iOS SDK 27.2 for iPhone and iPad on iOS/iPadOS 17.0 or later.\n' "$version" "$build"
