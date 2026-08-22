#!/bin/zsh
set -euo pipefail

APP="${1:-/Applications/OneView.app}"
SOURCE_APP="${2:-}"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"

[[ -d "$APP" ]] || { print -u2 "OneView.app not found: $APP"; exit 1; }
[[ -x "$LSREGISTER" ]] || { print -u2 "Launch Services registrar not found"; exit 1; }

if [[ -n "$SOURCE_APP" && "$SOURCE_APP" != "$APP" && -d "$SOURCE_APP" ]]; then
    "$LSREGISTER" -u "$SOURCE_APP"
fi
"$LSREGISTER" -f "$APP"
"$APP/Contents/MacOS/OneView" --make-default
