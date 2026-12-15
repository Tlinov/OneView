#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"
APP="${1:-$ROOT/Build/OneView.app}"
OUTPUT="$ROOT/Build/Releases"
validate_release_publication_contract
export ONEVIEW_EXPECT_SOURCE_COMMIT="${ONEVIEW_EXPECT_SOURCE_COMMIT:-$(
    git -C "$ROOT" rev-parse --verify HEAD
)}"
"$ROOT/scripts/verify-promotion-checkout.sh" exact "$ONEVIEW_EXPECT_SOURCE_COMMIT"
"$ROOT/scripts/verify-app.sh" --policy=distribution "$APP"
SOURCE_NOTES="$(release_notes_path)"

AUTH=()
if [[ -n "${ONEVIEW_NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
    AUTH=(--keychain-profile "$ONEVIEW_NOTARY_KEYCHAIN_PROFILE")
elif [[ -n "${ONEVIEW_NOTARY_KEY_PATH:-}" && -n "${ONEVIEW_NOTARY_KEY_ID:-}" && -n "${ONEVIEW_NOTARY_ISSUER_ID:-}" ]]; then
    [[ -f "$ONEVIEW_NOTARY_KEY_PATH" ]] || {
        print -u2 "notary API key not found: $ONEVIEW_NOTARY_KEY_PATH"
        exit 2
    }
    AUTH=(--key "$ONEVIEW_NOTARY_KEY_PATH" --key-id "$ONEVIEW_NOTARY_KEY_ID" --issuer "$ONEVIEW_NOTARY_ISSUER_ID")
else
    print -u2 "notarization credentials are unavailable; configure ONEVIEW_NOTARY_KEYCHAIN_PROFILE or the API key variables"
    exit 2
fi

/bin/mkdir -p "$OUTPUT"
SUBMISSION="$OUTPUT/.OneView-notary-submission.zip"
RESULT="$OUTPUT/notary-result.json"
LOG="$OUTPUT/notary-log.json"
/bin/rm -f "$SUBMISSION" "$RESULT" "$LOG"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$SUBMISSION"
/usr/bin/xcrun notarytool submit "${AUTH[@]}" \
    --wait --timeout 45m --output-format json "$SUBMISSION" > "$RESULT"
STATUS="$(/usr/bin/plutil -extract status raw "$RESULT")"
SUBMISSION_ID="$(/usr/bin/plutil -extract id raw "$RESULT")"
/usr/bin/xcrun notarytool log "${AUTH[@]}" "$SUBMISSION_ID" "$LOG"
[[ "$STATUS" == Accepted ]] || {
    print -u2 "notarization failed with status $STATUS; see $LOG"
    exit 1
}
ISSUES="$(/usr/bin/plutil -extract issues json -o - "$LOG" 2>/dev/null || print '[]')"
[[ "$ISSUES" == "[]" ]] || {
    print -u2 "notarization returned issues; see $LOG"
    exit 1
}

/usr/bin/xcrun stapler staple "$APP"
"$ROOT/scripts/verify-promotion-checkout.sh" exact "$ONEVIEW_EXPECT_SOURCE_COMMIT"
"$ROOT/scripts/verify-app.sh" --policy=notarized "$APP"

ARCHIVE="$OUTPUT/OneView-arm64.zip"
CHECKSUM="$ARCHIVE.sha256"
/bin/rm -f "$ARCHIVE" "$CHECKSUM"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$ARCHIVE"
SHA256="$(/usr/bin/shasum -a 256 "$ARCHIVE" | /usr/bin/awk '{print $1}')"
print -- "$SHA256  ${ARCHIVE:t}" > "$CHECKSUM"
SIGNATURE="$(/usr/bin/codesign -d --verbose=4 "$APP" 2>&1)"
TEAM_ID="$(print -r -- "$SIGNATURE" | /usr/bin/awk -F= '/^TeamIdentifier=/ {print $2; exit}')"
CDHASH="$(print -r -- "$SIGNATURE" | /usr/bin/awk -F= '/^CDHash=/ {print $2; exit}')"
CERTIFICATE_PREFIX="$OUTPUT/.codesign-certificate"
/usr/bin/codesign -d --extract-certificates "$CERTIFICATE_PREFIX" "$APP" 2>/dev/null
CERTIFICATE_SHA256="$(/usr/bin/openssl x509 -inform DER -in "${CERTIFICATE_PREFIX}0" \
    -noout -fingerprint -sha256 | /usr/bin/cut -d= -f2 | /usr/bin/tr -d ':')"
/bin/rm -f "${CERTIFICATE_PREFIX}"<->

RECEIPT="$OUTPUT/ReleaseReceipt.json"
RECEIPT_PLIST="$OUTPUT/.ReleaseReceipt.plist"
NOTES="$OUTPUT/release-notes.md"
/usr/bin/ditto "$SOURCE_NOTES" "$NOTES"
NOTES_SHA256="$(/usr/bin/shasum -a 256 "$NOTES" | /usr/bin/awk '{print $1}')"
/usr/bin/plutil -create xml1 "$RECEIPT_PLIST"
/usr/bin/plutil -insert schemaVersion -integer 2 "$RECEIPT_PLIST"
/usr/bin/plutil -insert version -string "$(manifest_value marketingVersion string)" "$RECEIPT_PLIST"
/usr/bin/plutil -insert buildNumber -integer "$(manifest_value buildNumber integer)" "$RECEIPT_PLIST"
/usr/bin/plutil -insert releaseTag -string "$(release_tag)" "$RECEIPT_PLIST"
/usr/bin/plutil -insert releaseRole -string "$(release_role)" "$RECEIPT_PLIST"
if [[ "$(release_role)" == stable ]]; then
    /usr/bin/plutil -insert requiredPredecessor -dictionary "$RECEIPT_PLIST"
    /usr/bin/plutil -insert requiredPredecessor.tag -string \
        "$(required_predecessor_value tag string)" "$RECEIPT_PLIST"
    /usr/bin/plutil -insert requiredPredecessor.releaseRole -string \
        "$(required_predecessor_value releaseRole string)" "$RECEIPT_PLIST"
    /usr/bin/plutil -insert requiredPredecessor.marketingVersion -string \
        "$(required_predecessor_value marketingVersion string)" "$RECEIPT_PLIST"
    /usr/bin/plutil -insert requiredPredecessor.buildNumber -integer \
        "$(required_predecessor_value buildNumber integer)" "$RECEIPT_PLIST"
    /usr/bin/plutil -insert requiredPredecessor.archiveSHA256 -string \
        "$(required_predecessor_value archiveSHA256 string)" "$RECEIPT_PLIST"
fi
/usr/bin/plutil -insert sourceCommit -string "$ONEVIEW_EXPECT_SOURCE_COMMIT" "$RECEIPT_PLIST"
/usr/bin/plutil -insert archiveName -string "${ARCHIVE:t}" "$RECEIPT_PLIST"
/usr/bin/plutil -insert archiveBytes -integer "$(/usr/bin/stat -f %z "$ARCHIVE")" "$RECEIPT_PLIST"
/usr/bin/plutil -insert archiveSHA256 -string "$SHA256" "$RECEIPT_PLIST"
/usr/bin/plutil -insert releaseNotesName -string "${NOTES:t}" "$RECEIPT_PLIST"
/usr/bin/plutil -insert releaseNotesBytes -integer \
    "$(/usr/bin/stat -f %z "$NOTES")" "$RECEIPT_PLIST"
/usr/bin/plutil -insert releaseNotesSHA256 -string "$NOTES_SHA256" "$RECEIPT_PLIST"
/usr/bin/plutil -insert minimumSystemVersion -string "$(manifest_value minimumSystemVersion string)" "$RECEIPT_PLIST"
/usr/bin/plutil -insert architectures -array "$RECEIPT_PLIST"
/usr/bin/plutil -insert architectures.0 -string "$(manifest_value architecture string)" "$RECEIPT_PLIST"
/usr/bin/plutil -insert signingTeamIdentifier -string "$TEAM_ID" "$RECEIPT_PLIST"
/usr/bin/plutil -insert codeDirectoryHash -string "$CDHASH" "$RECEIPT_PLIST"
/usr/bin/plutil -insert certificateSHA256 -string "$CERTIFICATE_SHA256" "$RECEIPT_PLIST"
/usr/bin/plutil -insert notarySubmissionID -string "$SUBMISSION_ID" "$RECEIPT_PLIST"
/usr/bin/plutil -insert notaryStatus -string "$STATUS" "$RECEIPT_PLIST"
/usr/bin/plutil -convert json -o "$RECEIPT" "$RECEIPT_PLIST"
/bin/rm -f "$RECEIPT_PLIST"

EXTRACTED="$(/usr/bin/mktemp -d "$OUTPUT/.verify.XXXXXX")"
trap '/bin/rm -rf "$EXTRACTED"' EXIT
/usr/bin/ditto -x -k "$ARCHIVE" "$EXTRACTED"
"$ROOT/scripts/verify-app.sh" --policy=notarized "$EXTRACTED/OneView.app"
"$ROOT/scripts/verify-app-runtime.sh" "$EXTRACTED/OneView.app"
echo "$ARCHIVE"
