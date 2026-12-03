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

check_field ITSAppUsesNonExemptEncryption bool raw false
check_field CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName string raw AppIcon
check_field 'CFBundleIcons~ipad.CFBundlePrimaryIcon.CFBundleIconName' string raw AppIcon

# The catalog must hold an opaque 1024-pixel AppIcon rendition for iPhone and iPad.
idioms=$(xcrun assetutil --info "$app/Assets.car" 2>/dev/null | python3 -c '
import json, sys
print(" ".join(sorted({
    entry.get("Idiom") for entry in json.load(sys.stdin)
    if entry.get("Name") == "AppIcon" and entry.get("AssetType") == "Icon Image"
    and entry.get("PixelWidth") == 1024 and entry.get("Opaque") is True
} & {"pad", "phone"})))
' 2>/dev/null) || idioms=""
if [[ "$idioms" != "pad phone" ]]; then
  echo "Archive is missing the compiled Jester AppIcon" >&2
  exit 1
fi

printf 'Verified unsigned Jester %s (%s) with iOS SDK 27.2, AppIcon and export compliance declaration for iPhone and iPad on iOS/iPadOS 17.0 or later.\n' "$version" "$build"
