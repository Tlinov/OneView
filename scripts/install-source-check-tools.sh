#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
DESTINATION="${ONEVIEW_SOURCE_TOOLS_DIR:-${RUNNER_TEMP:-$ROOT/.build}/OneViewSourceTools}"
SWIFTFORMAT_VERSION="0.60.1"
SWIFTFORMAT_SHA256="23b50c75f4223c477e822833c4cf819a1c9abbb6d00e892900bda1c3a8231afd"
SWIFTLINT_VERSION="0.63.2"
SWIFTLINT_SHA256="c59a405c85f95b92ced677a500804e081596a4cae4a6a485af76065557d6ed29"
ACTIONLINT_VERSION="1.7.12"
ACTIONLINT_SHA256="aba9ced2dee8d27fecca3dc7feb1a7f9a52caefa1eb46f3271ea66b6e0e6953f"

tool_version() {
    local executable="$1"
    [[ -x "$executable" ]] || return 1
    "$executable" --version 2>/dev/null | /usr/bin/head -1
}

if [[ "$(tool_version "$DESTINATION/swiftformat" || true)" == "$SWIFTFORMAT_VERSION" && \
      "$(tool_version "$DESTINATION/swiftlint" || true)" == "$SWIFTLINT_VERSION" && \
      "$(tool_version "$DESTINATION/actionlint" || true)" == "$ACTIONLINT_VERSION" ]]; then
    print -r -- "$DESTINATION"
    exit 0
fi

STAGING="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-source-tools.XXXXXX")"
cleanup() {
    /bin/rm -rf "$STAGING"
}
trap cleanup EXIT HUP INT TERM

download_verified() {
    local url="$1"
    local sha256="$2"
    local archive="$3"
    /usr/bin/curl --fail --location --silent --show-error "$url" --output "$archive"
    print -r -- "$sha256  $archive" | /usr/bin/shasum -a 256 --check --status
}

download_verified \
    "https://github.com/nicklockwood/SwiftFormat/releases/download/$SWIFTFORMAT_VERSION/swiftformat.zip" \
    "$SWIFTFORMAT_SHA256" \
    "$STAGING/swiftformat.zip"
download_verified \
    "https://github.com/realm/SwiftLint/releases/download/$SWIFTLINT_VERSION/portable_swiftlint.zip" \
    "$SWIFTLINT_SHA256" \
    "$STAGING/swiftlint.zip"
download_verified \
    "https://github.com/rhysd/actionlint/releases/download/v$ACTIONLINT_VERSION/actionlint_${ACTIONLINT_VERSION}_darwin_arm64.tar.gz" \
    "$ACTIONLINT_SHA256" \
    "$STAGING/actionlint.tar.gz"

/usr/bin/ditto -x -k "$STAGING/swiftformat.zip" "$STAGING/swiftformat"
/usr/bin/ditto -x -k "$STAGING/swiftlint.zip" "$STAGING/swiftlint"
/bin/mkdir "$STAGING/actionlint"
/usr/bin/tar -xzf "$STAGING/actionlint.tar.gz" -C "$STAGING/actionlint" actionlint
/bin/chmod 755 "$STAGING/swiftformat/swiftformat" "$STAGING/swiftlint/swiftlint" \
    "$STAGING/actionlint/actionlint"

/bin/rm -rf "$DESTINATION"
/bin/mkdir -p "$DESTINATION"
/bin/mv "$STAGING/swiftformat/swiftformat" "$DESTINATION/swiftformat"
/bin/mv "$STAGING/swiftlint/swiftlint" "$DESTINATION/swiftlint"
/bin/mv "$STAGING/actionlint/actionlint" "$DESTINATION/actionlint"

[[ "$(tool_version "$DESTINATION/swiftformat")" == "$SWIFTFORMAT_VERSION" ]]
[[ "$(tool_version "$DESTINATION/swiftlint")" == "$SWIFTLINT_VERSION" ]]
[[ "$(tool_version "$DESTINATION/actionlint")" == "$ACTIONLINT_VERSION" ]]
print -r -- "$DESTINATION"
