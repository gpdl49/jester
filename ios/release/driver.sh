#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "Usage: driver.sh archive MODE ARCHIVE BUILD_NUMBER | verify-ipa APP_PATH" >&2
  exit 1
}

command=${1:-}
shift || usage
case "$command" in
  archive)
    [[ $# == 3 ]] || usage
    mode=$1 archive=$2 build=$3
    ;;
  verify-ipa)
    [[ $# == 1 ]] || usage
    mode=verify-signed
    ;;
  *) usage ;;
esac

case "$mode" in
  verify-unsigned)
    unset IOS_DEVELOPMENT_TEAM IOS_OIDC_CLIENT_ID
    ;;
  verify-signed|upload)
    if [[ ! "${IOS_DEVELOPMENT_TEAM:-}" =~ ^[A-Z0-9]{10}$ ||
          ! "${IOS_OIDC_CLIENT_ID:-}" =~ ^[A-Za-z0-9._@-]+$ ]]; then
      echo "Expected an Apple team ID and a public OIDC client ID for distribution" >&2
      exit 1
    fi
    ;;
  *) usage ;;
esac

ios_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
version=$(sed -nE 's/^MARKETING_VERSION[[:blank:]]*=[[:blank:]]*([0-9]+\.[0-9]+\.[0-9]+)[[:blank:]]*$/\1/p' "$ios_dir/Version.xcconfig")
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Expected one major.minor.patch marketing version in ios/Version.xcconfig" >&2
  exit 1
fi

if [[ "$command" == verify-ipa ]]; then
  app=$1
  [[ -d "$app" && "$app" == *.app ]] || usage
  build=$(plutil -extract CFBundleVersion raw -expect string -o - "$app/Info.plist")
else
  app="$archive/Products/Applications/Jester.app"
fi
if [[ ! "$build" =~ ^[1-9][0-9]*$ ]]; then
  echo "Expected a positive integer build number" >&2
  exit 1
fi

if [[ "$command" == verify-ipa ]]; then
  exec bash "$ios_dir/release/verify-archive.sh" "$app" "$version" "$build"
fi

if [[ "$mode" == verify-unsigned ]]; then
  python3 "$ios_dir/release/test-verify-archive.py" >&2
fi

team=${IOS_DEVELOPMENT_TEAM:-}
client_id=${IOS_OIDC_CLIENT_ID:-}
project=${IOS_PROJECT:-"$ios_dir/Jester.xcodeproj"}
scheme=${IOS_SCHEME:-Jester}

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

xcodebuild archive -project "$project" -scheme "$scheme" \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "${archive%.xcarchive}-DerivedData" -archivePath "$archive" \
  "${signing[@]}" DEVELOPMENT_TEAM="$team" \
  CURRENT_PROJECT_VERSION="$build" JESTER_OIDC_CLIENT_ID="$client_id" -quiet >&2

bash "$ios_dir/release/verify-archive.sh" "$app" "$version" "$build"
