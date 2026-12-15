#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"
MODE="${1:---dry-run}"
REUSE_APP="${2:-}"
validate_release_manifest

case "$MODE" in
    --verify-archive | --dry-run)
        [[ "$REUSE_APP" == --reuse-app ]] || "$ROOT/scripts/package-app.sh" release development
        APP="$ROOT/Build/OneView.app"
        "$ROOT/scripts/verify-app.sh" --policy=development "$APP"
        OUTPUT="$ROOT/Build/Releases/DryRun"
        if [[ "$MODE" == --verify-archive ]]; then
            OUTPUT="$ROOT/Build/Releases/ArchiveCheck"
        fi
        /bin/rm -rf "$OUTPUT"
        /bin/mkdir -p "$OUTPUT"
        ARCHIVE="$OUTPUT/OneView-arm64.zip"
        /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$ARCHIVE"
        /usr/bin/shasum -a 256 "$ARCHIVE" > "$ARCHIVE.sha256"
        EXTRACTED="$(/usr/bin/mktemp -d "$OUTPUT/.verify.XXXXXX")"
        trap '/bin/rm -rf "$EXTRACTED"' EXIT
        /usr/bin/ditto -x -k "$ARCHIVE" "$EXTRACTED"
        "$ROOT/scripts/verify-app.sh" --policy=development "$EXTRACTED/OneView.app"
        /usr/bin/shasum -a 256 -c "$ARCHIVE.sha256"
        if [[ "$MODE" == --dry-run ]]; then
            "$ROOT/scripts/verify-app-runtime.sh" "$EXTRACTED/OneView.app"
            echo "Release dry-run passed: $ARCHIVE"
        else
            echo "Archive, checksum and extracted app verified without launching: $ARCHIVE"
        fi
        ;;
    --notarize)
        validate_release_publication_contract
        export ONEVIEW_EXPECT_SOURCE_COMMIT="${ONEVIEW_EXPECT_SOURCE_COMMIT:-$(
            git -C "$ROOT" rev-parse --verify HEAD
        )}"
        "$ROOT/scripts/reserve-release-tag.sh" verify "$ONEVIEW_EXPECT_SOURCE_COMMIT"
        "$ROOT/scripts/package_release_evidence.py" verify
        "$ROOT/scripts/package-app.sh" release distribution
        "$ROOT/scripts/notarize-app.sh" "$ROOT/Build/OneView.app"
        ;;
    *)
        print -u2 "usage: release-app.sh --verify-archive|--dry-run [--reuse-app] | --notarize"
        exit 2
        ;;
esac
