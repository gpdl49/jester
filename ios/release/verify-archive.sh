#!/usr/bin/env bash
set -euo pipefail

archive=${1:?Usage: verify-archive.sh ARCHIVE MARKETING_VERSION BUILD_NUMBER}
version=${2:?Supply the expected marketing version}
build=${3:?Supply the expected build number}
client_id=${IOS_OIDC_CLIENT_ID:-}
team=${IOS_DEVELOPMENT_TEAM:-}
app="$archive/Products/Applications/Jester.app"
info="$app/Info.plist"

check_field() {
  local key=$1 type=$2 format=$3 expected=$4 actual
  if ! actual=$(plutil -extract "$key" "$format" -expect "$type" -o - "$info" 2>/dev/null) ||
    [[ "$actual" != "$expected" ]]; then
    printf 'Archive check failed for %s%s\n' "${label:-}" "$key" >&2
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

# The share extension ships inside the app with the same version and build.
appexes=("$app"/PlugIns/*.appex)
if [[ "${appexes[*]}" != "$app/PlugIns/JesterShare.appex" ]]; then
  echo "Archive must embed exactly one extension, JesterShare.appex" >&2
  exit 1
fi
info="$app/PlugIns/JesterShare.appex/Info.plist"
label="JesterShare "
check_field DTSDKName string raw iphoneos27.2
check_field CFBundleIdentifier string raw xyz.vidur.jester.share
check_field CFBundleShortVersionString string raw "$version"
check_field CFBundleVersion string raw "$build"
check_field MinimumOSVersion string raw 17.0
check_field UIDeviceFamily array json '[1,2]'
check_field JesterOIDCClientID string raw "$client_id"
check_field NSExtension.NSExtensionPointIdentifier string raw com.apple.share-services
check_field NSExtension.NSExtensionAttributes.NSExtensionActivationRule dictionary json \
  '{"NSExtensionActivationSupportsImageWithMaxCount":10}'
info="$app/Info.plist"
label=""

# A distribution archive must be signed with the team, and both bundles must
# carry exactly the shared Keychain group, or the extension can't read the
# app's sign-in.
check_signature() {
  local bundle=$1 identifier=$2 entitlements groups
  if ! entitlements=$(codesign -d --entitlements - --xml "$bundle" 2>/dev/null) ||
    [[ -z "$entitlements" ]]; then
    printf 'Archive check failed: %s is not signed with entitlements\n' "${bundle##*/}" >&2
    exit 1
  fi
  if [[ "$(plutil -extract application-identifier raw -o - - <<<"$entitlements" 2>/dev/null)" != "$team.$identifier" ]]; then
    printf 'Archive check failed for %s application-identifier\n' "${bundle##*/}" >&2
    exit 1
  fi
  groups=$(plutil -extract keychain-access-groups json -o - - <<<"$entitlements" 2>/dev/null) || groups=""
  if [[ "$groups" != "[\"$team.xyz.vidur.jester.shared\"]" ]]; then
    printf 'Archive check failed for %s keychain-access-groups\n' "${bundle##*/}" >&2
    exit 1
  fi
}

signed="unsigned"
if [[ -n "$team" ]]; then
  check_signature "$app" xyz.vidur.jester
  check_signature "$app/PlugIns/JesterShare.appex" xyz.vidur.jester.share
  signed="team-signed"
fi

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

printf 'Verified %s Jester %s (%s) with iOS SDK 27.2, AppIcon, share extension and export compliance declaration for iPhone and iPad on iOS/iPadOS 17.0 or later.\n' "$signed" "$version" "$build"
