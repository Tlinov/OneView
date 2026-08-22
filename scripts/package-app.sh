#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
CONFIGURATION="${1:-release}"
APP="$ROOT/Build/OneView.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

resolve_signing_identity() {
    if [[ -n "${ONEVIEW_CODESIGN_IDENTITY:-}" ]]; then
        print -- "$ONEVIEW_CODESIGN_IDENTITY"
        return
    fi

    local identities identity
    identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    identity="$(print -r -- "$identities" | awk -F\" '/Developer ID Application:/ { print $2; exit }')"
    if [[ -z "$identity" ]]; then
        identity="$(print -r -- "$identities" | awk -F\" '/Apple Development:/ { print $2; exit }')"
    fi
    print -- "${identity:--}"
}

cd "$ROOT"
swift build -c "$CONFIGURATION"
swift "$ROOT/scripts/generate-app-icon.swift"
BIN_PATH="$(swift build -c "$CONFIGURATION" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES"
cp "$BIN_PATH/OneView" "$MACOS/OneView"
cp -R "$BIN_PATH/OneView_OneView.bundle/Resources/DocumentRenderer" "$RESOURCES/DocumentRenderer"
# Build-контракт целостности бандла живёт в репозитории и verify.mjs,
# в поставку идут только исполняемые ресурсы и лицензии.
rm -f "$RESOURCES/DocumentRenderer"/*.metadata.json \
    "$RESOURCES/DocumentRenderer"/*.sha256 \
    "$RESOURCES/DocumentRenderer/README.md"
cp "$ROOT/Resources/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$RESOURCES/AppIcon.icns"

SIGNING_IDENTITY="$(resolve_signing_identity)"
codesign --force --deep --sign "$SIGNING_IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
if [[ "$SIGNING_IDENTITY" == "-" ]]; then
    print -u2 "warning: no persistent signing identity found; macOS privacy grants may reset after rebuilds"
else
    echo "Signed with $SIGNING_IDENTITY"
fi
echo "$APP"
