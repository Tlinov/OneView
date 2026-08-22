#!/bin/zsh
set -euo pipefail

SOURCE="${1:?path to the packaged OneView.app is required}"
DESTINATION="${2:-/Applications/OneView.app}"
STAGING="${DESTINATION}.installing.$$"

[[ -d "$SOURCE" ]] || { print -u2 "OneView.app not found: $SOURCE"; exit 1; }
mkdir -p "${DESTINATION:h}"
rm -rf "$STAGING"
trap 'rm -rf "$STAGING"' EXIT

ditto "$SOURCE" "$STAGING"
codesign --verify --deep --strict "$STAGING"
rm -rf "$DESTINATION"
mv "$STAGING" "$DESTINATION"
trap - EXIT

echo "$DESTINATION"
