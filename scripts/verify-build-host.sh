#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"

MODE="${1:-build}"
[[ "$MODE" == "build" || "$MODE" == "--performance" ]] || {
    print -u2 "usage: verify-build-host.sh [--performance]"
    exit 64
}

EXPECTED_ARCHITECTURE="$(manifest_value architecture string)"
EXPECTED_MACOS_MAJOR="${$(manifest_value minimumSystemVersion string)%%.*}"
ACTUAL_ARCHITECTURE="$(/usr/bin/uname -m)"
ACTUAL_MACOS_MAJOR="${$(/usr/bin/sw_vers -productVersion)%%.*}"

[[ "$ACTUAL_ARCHITECTURE" == "$EXPECTED_ARCHITECTURE" ]] || {
    print -u2 "release host architecture is $ACTUAL_ARCHITECTURE; expected $EXPECTED_ARCHITECTURE"
    exit 1
}
(( ACTUAL_MACOS_MAJOR >= EXPECTED_MACOS_MAJOR )) || {
    print -u2 "release host macOS major is $ACTUAL_MACOS_MAJOR; expected $EXPECTED_MACOS_MAJOR or later"
    exit 1
}

if [[ "$MODE" == "--performance" ]]; then
    ACTUAL_PROCESSORS="$(/usr/sbin/sysctl -n hw.ncpu)"
    ACTUAL_MEMORY_BYTES="$(/usr/sbin/sysctl -n hw.memsize)"
    MINIMUM_PROCESSORS=5
    MINIMUM_MEMORY_BYTES=$(( 14 * 1024 * 1024 * 1024 ))
    (( ACTUAL_PROCESSORS >= MINIMUM_PROCESSORS )) || {
        print -u2 "release evidence host has $ACTUAL_PROCESSORS processors; expected at least $MINIMUM_PROCESSORS"
        exit 1
    }
    (( ACTUAL_MEMORY_BYTES >= MINIMUM_MEMORY_BYTES )) || {
        print -u2 "release evidence host has $ACTUAL_MEMORY_BYTES bytes of memory; expected at least $MINIMUM_MEMORY_BYTES"
        exit 1
    }
    print "Verified performance host: $ACTUAL_PROCESSORS processors, $ACTUAL_MEMORY_BYTES bytes"
fi

print "Verified build host: macOS $ACTUAL_MACOS_MAJOR $ACTUAL_ARCHITECTURE"
