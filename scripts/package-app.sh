#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
CONFIGURATION="${1:-release}"
POLICY="${2:-development}"
APP="$ROOT/Build/OneView.app"

[[ "$CONFIGURATION" == debug || "$CONFIGURATION" == release ]] || {
    print -u2 "usage: package-app.sh [debug|release] [development|distribution]"
    exit 2
}
[[ "$POLICY" == development || "$POLICY" == distribution ]] || {
    print -u2 "usage: package-app.sh [debug|release] [development|distribution]"
    exit 2
}

"$ROOT/scripts/app-bundle-signer.sh" preflight "$POLICY"
"$ROOT/scripts/app-bundle-builder.sh" build "$CONFIGURATION" "$POLICY" >/dev/null
"$ROOT/scripts/app-bundle-signer.sh" sign "$POLICY" "$APP"
"$ROOT/scripts/verify-app.sh" --policy="$POLICY" "$APP"
print -r -- "$APP"
