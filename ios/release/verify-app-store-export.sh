#!/usr/bin/env bash
# Unzip the App Store export IPA and run verify-archive.sh on Jester.app.
set -euo pipefail

version=${1:?Usage: verify-app-store-export.sh MARKETING_VERSION BUILD_NUMBER}
build=${2:?Usage: verify-app-store-export.sh MARKETING_VERSION BUILD_NUMBER}
ios_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

ipa=$(bash "$ios_dir/release/resolve-app-store-ipa.sh")
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

if ! unzip -q "$ipa" -d "$tmpdir"; then
  echo "error: failed to unzip App Store export" >&2
  exit 1
fi

app="$tmpdir/Payload/Jester.app"
if [[ ! -d "$app" ]]; then
  echo "error: App Store export does not contain Payload/Jester.app" >&2
  exit 1
fi

bash "$ios_dir/release/verify-archive.sh" "$app" "$version" "$build"