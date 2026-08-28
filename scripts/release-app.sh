#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"
MODE="${1:---dry-run}"
REUSE_APP="${2:-}"
validate_release_manifest

case "$MODE" in
    --dry-run)
        [[ "$REUSE_APP" == --reuse-app ]] || "$ROOT/scripts/package-app.sh" release development
        APP="$ROOT/Build/OneView.app"
        "$ROOT/scripts/verify-app.sh" --policy=development "$APP"
        OUTPUT="$ROOT/Build/Releases/DryRun"
        /bin/rm -rf "$OUTPUT"
        /bin/mkdir -p "$OUTPUT"
        ARCHIVE="$OUTPUT/OneView-arm64.zip"
        /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$ARCHIVE"
        /usr/bin/shasum -a 256 "$ARCHIVE" > "$ARCHIVE.sha256"
        EXTRACTED="$(/usr/bin/mktemp -d "$OUTPUT/.verify.XXXXXX")"
        trap '/bin/rm -rf "$EXTRACTED"' EXIT
        /usr/bin/ditto -x -k "$ARCHIVE" "$EXTRACTED"
        "$ROOT/scripts/verify-app.sh" --policy=development "$EXTRACTED/OneView.app"
        "$ROOT/scripts/verify-app-runtime.sh" "$EXTRACTED/OneView.app"
        echo "Release dry-run passed: $ARCHIVE"
        ;;
    --notarize)
        validate_release_publication_contract
        [[ -z "$(git -C "$ROOT" status --porcelain)" ]] || {
            print -u2 "release source tree must be clean"
            exit 2
        }
        PROMOTION_SHA="${ONEVIEW_EXPECT_SOURCE_COMMIT:-$(
            git -C "$ROOT" rev-parse --verify HEAD
        )}"
        "$ROOT/scripts/reserve-release-tag.sh" verify "$PROMOTION_SHA"
        "$ROOT/scripts/package-app.sh" release distribution
        "$ROOT/scripts/notarize-app.sh" "$ROOT/Build/OneView.app"
        ;;
    *)
        print -u2 "usage: release-app.sh --dry-run [--reuse-app] | --notarize"
        exit 2
        ;;
esac
