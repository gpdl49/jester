#!/usr/bin/env bash
# Print the single App Store export .ipa path from CI_APP_STORE_SIGNED_APP_PATH.
set -euo pipefail

path=${CI_APP_STORE_SIGNED_APP_PATH:-}
if [[ -z "$path" ]]; then
  echo "error: CI_APP_STORE_SIGNED_APP_PATH is not set" >&2
  exit 1
fi

if [[ -f "$path" ]]; then
  if [[ "$path" == *.ipa ]]; then
    printf '%s\n' "$path"
    exit 0
  fi
  echo "error: CI_APP_STORE_SIGNED_APP_PATH must be an .ipa file or a directory containing one" >&2
  exit 1
fi

if [[ ! -d "$path" ]]; then
  echo "error: CI_APP_STORE_SIGNED_APP_PATH does not exist" >&2
  exit 1
fi

shopt -s nullglob
ipas=("$path"/*.ipa)
shopt -u nullglob

if (( ${#ipas[@]} != 1 )); then
  echo "error: expected exactly one .ipa in CI_APP_STORE_SIGNED_APP_PATH, found ${#ipas[@]}" >&2
  exit 1
fi
printf '%s\n' "${ipas[0]}"