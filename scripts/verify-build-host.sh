#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"

EXPECTED_ARCHITECTURE="$(manifest_value architecture string)"
EXPECTED_MACOS_MAJOR="${$(manifest_value minimumSystemVersion string)%%.*}"
ACTUAL_ARCHITECTURE="$(/usr/bin/uname -m)"
ACTUAL_MACOS_MAJOR="${$(/usr/bin/sw_vers -productVersion)%%.*}"

[[ "$ACTUAL_ARCHITECTURE" == "$EXPECTED_ARCHITECTURE" ]] || {
    print -u2 "release host architecture is $ACTUAL_ARCHITECTURE; expected $EXPECTED_ARCHITECTURE"
    exit 1
}
[[ "$ACTUAL_MACOS_MAJOR" == "$EXPECTED_MACOS_MAJOR" ]] || {
    print -u2 "release host macOS major is $ACTUAL_MACOS_MAJOR; expected $EXPECTED_MACOS_MAJOR"
    exit 1
}

print "Verified build host: macOS $ACTUAL_MACOS_MAJOR $ACTUAL_ARCHITECTURE"
