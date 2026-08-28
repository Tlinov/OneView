#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"
MODE="${1:---dry-run}"
OUTPUT="$ROOT/Build/Releases"
ARCHIVE="$OUTPUT/OneView-arm64.zip"
CHECKSUM="$ARCHIVE.sha256"
RECEIPT="$OUTPUT/ReleaseReceipt.json"
NOTES="$OUTPUT/release-notes.md"
VERSION="$(manifest_value marketingVersion string)"
TAG="$(release_tag)"
RELEASE_ROLE="$(release_role)"
REPOSITORY="$(manifest_value releaseRepository string)"
SITE_URL="$(manifest_value sparkleFeedURL string)"
SITE_URL="${SITE_URL%/appcast.xml}"
PUBLIC_RELEASE_TARGET=main

source "$ROOT/scripts/release-publisher/PublicationArtifacts.sh"
source "$ROOT/scripts/release-publisher/GitHubDraftState.sh"
source "$ROOT/scripts/release-publisher/BootstrapPublication.sh"
source "$ROOT/scripts/release-publisher/PublicationSelfTests.sh"

if [[ "$MODE" == --self-test ]]; then
    self_test_publication_state
    exit
fi

validate_release_publication_contract
[[ -f "$ARCHIVE" && -f "$CHECKSUM" && -f "$RECEIPT" ]] || {
    print -u2 "notarized release artifacts are incomplete in $OUTPUT"
    exit 2
}
EXPECTED_SHA="$(/usr/bin/plutil -extract archiveSHA256 raw "$RECEIPT")"
ACTUAL_SHA="$(/usr/bin/shasum -a 256 "$ARCHIVE" | /usr/bin/awk '{print $1}')"
ARCHIVE_BYTES="$(/usr/bin/stat -f %z "$ARCHIVE")"
CURRENT_COMMIT="$(git -C "$ROOT" rev-parse --verify HEAD)"
[[ "$(/usr/bin/plutil -extract schemaVersion raw "$RECEIPT")" == 2 ]]
[[ "$EXPECTED_SHA" == "$ACTUAL_SHA" ]]
[[ "$(/usr/bin/awk 'NR == 1 { print $1 }' "$CHECKSUM")" == "$ACTUAL_SHA" ]]
[[ "$(/usr/bin/awk 'NR == 1 { print $2 }' "$CHECKSUM")" == "${ARCHIVE:t}" ]]
[[ "$(/usr/bin/plutil -extract version raw "$RECEIPT")" == "$VERSION" ]]
[[ "$(/usr/bin/plutil -extract buildNumber raw "$RECEIPT")" == "$(manifest_value buildNumber integer)" ]]
[[ "$(/usr/bin/plutil -extract releaseTag raw "$RECEIPT")" == "$TAG" ]]
[[ "$(/usr/bin/plutil -extract releaseRole raw "$RECEIPT")" == "$RELEASE_ROLE" ]]
[[ "$(/usr/bin/plutil -extract sourceCommit raw "$RECEIPT")" == "$CURRENT_COMMIT" ]]
[[ "$(/usr/bin/plutil -extract archiveName raw "$RECEIPT")" == "${ARCHIVE:t}" ]]
[[ "$(/usr/bin/plutil -extract archiveBytes raw "$RECEIPT")" == "$ARCHIVE_BYTES" ]]
SOURCE_NOTES="$(release_notes_path)"
assert_same_file "$SOURCE_NOTES" "$NOTES" "source-owned release notes"
verify_release_notes_receipt "$RECEIPT" "$NOTES"
[[ "$(/usr/bin/plutil -extract minimumSystemVersion raw "$RECEIPT")" == \
    "$(manifest_value minimumSystemVersion string)" ]]
[[ "$(/usr/bin/plutil -extract notaryStatus raw "$RECEIPT")" == Accepted ]]
[[ "$(/usr/bin/plutil -extract signingTeamIdentifier raw "$RECEIPT")" == "$(manifest_value signingTeamIdentifier string)" ]]
[[ "$(/usr/bin/plutil -extract architectures.0 raw "$RECEIPT")" == "$(manifest_value architecture string)" ]]
if [[ "$RELEASE_ROLE" == stable ]]; then
    [[ "$(/usr/bin/plutil -extract requiredPredecessor.tag raw "$RECEIPT")" == \
        "$(required_predecessor_value tag string)" ]]
    [[ "$(/usr/bin/plutil -extract requiredPredecessor.releaseRole raw "$RECEIPT")" == \
        "$(required_predecessor_value releaseRole string)" ]]
    [[ "$(/usr/bin/plutil -extract requiredPredecessor.marketingVersion raw "$RECEIPT")" == \
        "$(required_predecessor_value marketingVersion string)" ]]
    [[ "$(/usr/bin/plutil -extract requiredPredecessor.buildNumber raw "$RECEIPT")" == \
        "$(required_predecessor_value buildNumber integer)" ]]
    [[ "$(/usr/bin/plutil -extract requiredPredecessor.archiveSHA256 raw "$RECEIPT")" == \
        "$(required_predecessor_value archiveSHA256 string)" ]]
fi

TEMPORARY_ROOT="$(/usr/bin/mktemp -d "$OUTPUT/.publish.XXXXXX")"
cleanup() {
    /bin/rm -rf "$TEMPORARY_ROOT"
}
trap cleanup EXIT
trap 'trap - EXIT HUP INT TERM; cleanup; exit 129' HUP
trap 'trap - EXIT HUP INT TERM; cleanup; exit 130' INT
trap 'trap - EXIT HUP INT TERM; cleanup; exit 143' TERM
ARCHIVE_CANDIDATE_DIRECTORY="$TEMPORARY_ROOT/candidate"
/bin/mkdir -p "$ARCHIVE_CANDIDATE_DIRECTORY"
/usr/bin/ditto -x -k "$ARCHIVE" "$ARCHIVE_CANDIDATE_DIRECTORY"
ARCHIVE_CANDIDATE="$ARCHIVE_CANDIDATE_DIRECTORY/OneView.app"
"$ROOT/scripts/verify-app.sh" --policy=notarized "$ARCHIVE_CANDIDATE"

if [[ "$MODE" == --dry-run ]]; then
    echo "Publication dry-run: $REPOSITORY $TAG $ACTUAL_SHA $ARCHIVE_BYTES bytes"
    exit 0
fi
[[ "$MODE" == --execute ]] || { print -u2 "usage: publish-release.sh --dry-run | --execute"; exit 2; }
[[ -z "$(git -C "$ROOT" status --porcelain)" ]] || {
    print -u2 "release source tree must be clean"
    exit 2
}
PROMOTION_SHA="${ONEVIEW_EXPECT_SOURCE_COMMIT:-$CURRENT_COMMIT}"
"$ROOT/scripts/reserve-release-tag.sh" verify "$PROMOTION_SHA"
: "${GH_TOKEN:?GH_TOKEN must be scoped only to the public release repository}"
: "${SPARKLE_GENERATE_APPCAST:?path to Sparkle 2.9.6 generate_appcast is required}"
: "${ONEVIEW_SPARKLE_PRIVATE_KEY:?Sparkle EdDSA private key is required}"
: "${ONEVIEW_RELEASE_SITE_CHECKOUT:?clean checkout of the public release repository is required}"

IMMUTABLE="$(gh api -H 'X-GitHub-Api-Version: 2026-03-10' \
    "repos/$REPOSITORY/immutable-releases" --jq .enabled 2>/dev/null || true)"
[[ "$IMMUTABLE" == true ]] || {
    print -u2 "GitHub immutable releases are not enabled for $REPOSITORY"
    exit 2
}
[[ -z "$(git -C "$ONEVIEW_RELEASE_SITE_CHECKOUT" status --porcelain)" ]] || {
    print -u2 "public release checkout is not clean"
    exit 2
}

SITE_REMOTE="$(git -C "$ONEVIEW_RELEASE_SITE_CHECKOUT" remote get-url origin)"
SITE="$TEMPORARY_ROOT/public-release-site"
git clone --quiet --no-hardlinks "$ONEVIEW_RELEASE_SITE_CHECKOUT" "$SITE"
git -C "$SITE" remote set-url origin "$SITE_REMOTE"
# actions/checkout keeps its fine-grained token in repository-local HTTP
# configuration. The isolated publication clone must inherit that credential
# transport without copying any credential into files or command output.
while IFS= read -r credential_entry; do
    credential_key="${credential_entry%% *}"
    credential_value="${credential_entry#* }"
    git -C "$SITE" config --local "$credential_key" "$credential_value"
done < <(git -C "$ONEVIEW_RELEASE_SITE_CHECKOUT" config --local --get-regexp \
    '^http\..*\.extraheader$' || true)
git -C "$SITE" fetch --quiet origin main --tags

if [[ "$RELEASE_ROLE" == bootstrapPredecessor ]]; then
    assert_bootstrap_release_history "$SITE"
fi
ensure_exact_github_release

REMOTE_TAG_SHA="$(git -C "$SITE" ls-remote --refs origin "refs/tags/$TAG" | \
    /usr/bin/awk 'NR == 1 { print $1 }')"
REMOTE_BASE_MAIN_SHA="$(git -C "$SITE" ls-remote --refs origin refs/heads/main | \
    /usr/bin/awk 'NR == 1 { print $1 }')"
TAG_HAS_SITE_TREE=0
if [[ -n "$REMOTE_TAG_SHA" ]] && git -C "$SITE" cat-file -e \
    "$REMOTE_TAG_SHA:releases/$TAG/OneView-arm64.zip" 2>/dev/null; then
    TAG_HAS_SITE_TREE=1
fi
SITE_TAG_STATE="$(classify_site_tag "$ONEVIEW_RELEASE_WAS_PUBLISHED" \
    "$REMOTE_TAG_SHA" "$REMOTE_BASE_MAIN_SHA" "$TAG_HAS_SITE_TREE")"
SITE_PHASE_EXISTS=0
if [[ "$SITE_TAG_STATE" == completed ]]; then
    git -C "$SITE" checkout --quiet --detach "refs/tags/$TAG"
    SITE_PHASE_EXISTS=1
else
    if [[ "$SITE_TAG_STATE" == provisional ]]; then
        git -C "$SITE" push --quiet origin ":refs/tags/$TAG"
        git -C "$SITE" update-ref -d "refs/tags/$TAG"
        [[ -z "$(git -C "$SITE" ls-remote --refs origin "refs/tags/$TAG")" ]] || {
            print -u2 "provisional draft tag could not be retired"
            exit 1
        }
    fi
    git -C "$SITE" checkout --quiet -B main origin/main
fi

VERSION_DIRECTORY="$SITE/releases/$TAG"
if [[ "$RELEASE_ROLE" == bootstrapPredecessor ]]; then
    publish_bootstrap_release "$SITE" "$VERSION_DIRECTORY" "$SITE_PHASE_EXISTS"
    exit
fi
if [[ "$SITE_PHASE_EXISTS" == 0 ]]; then
    [[ ! -e "$VERSION_DIRECTORY" ]] || {
        print -u2 "unowned site content already exists at releases/$TAG"
        exit 2
    }
    /bin/mkdir -p "$VERSION_DIRECTORY"
    /bin/cp "$ARCHIVE" "$CHECKSUM" "$RECEIPT" "$NOTES" "$VERSION_DIRECTORY/"
    /bin/rm -rf "$SITE/releases/latest"
    /bin/mkdir -p "$SITE/releases/latest"
    /bin/cp "$ARCHIVE" "$CHECKSUM" "$RECEIPT" "$NOTES" "$SITE/releases/latest/"

    VERSION_DIRECTORIES=("${(@f)$(/usr/bin/find "$SITE/releases" -mindepth 1 \
        -maxdepth 1 -type d -name 'v*' | /usr/bin/sort -Vr)}")
    if (( ${#VERSION_DIRECTORIES} > 10 )); then
        for expired in "${VERSION_DIRECTORIES[@]:10}"; do
            /bin/rm -rf "$expired"
        done
        VERSION_DIRECTORIES=("${VERSION_DIRECTORIES[@]:0:10}")
    fi

    /bin/rm -rf "$SITE/updates"
    /bin/mkdir -p "$SITE/updates"
    APPCAST_SOURCE="$TEMPORARY_ROOT/appcast"
    /bin/mkdir -p "$APPCAST_SOURCE"
    for directory in "${VERSION_DIRECTORIES[@]}"; do
        historicalTag="${directory:t}"
        historicalVersion="${historicalTag#v}"
        updateName="OneView-$historicalVersion-arm64"
        /bin/cp "$directory/OneView-arm64.zip" "$SITE/updates/$updateName.zip"
        /bin/cp "$directory/OneView-arm64.zip" "$APPCAST_SOURCE/$updateName.zip"
        if [[ -f "$directory/release-notes.md" ]]; then
            /bin/cp "$directory/release-notes.md" "$APPCAST_SOURCE/$updateName.md"
        fi
    done

    print -rn -- "$ONEVIEW_SPARKLE_PRIVATE_KEY" | "$SPARKLE_GENERATE_APPCAST" \
        --ed-key-file - --maximum-versions 10 --maximum-deltas 0 \
        --download-url-prefix "$SITE_URL/updates/" \
        --release-notes-url-prefix "$SITE_URL/updates/" \
        -o "$APPCAST_SOURCE/appcast.xml" "$APPCAST_SOURCE"
    /bin/cp "$APPCAST_SOURCE/appcast.xml" "$SITE/appcast.xml"
    for directory in "${VERSION_DIRECTORIES[@]}"; do
        historicalTag="${directory:t}"
        historicalVersion="${historicalTag#v}"
        updateName="OneView-$historicalVersion-arm64"
        [[ -f "$APPCAST_SOURCE/$updateName.md" ]] || {
            print -u2 "signed release notes are missing for $historicalTag"
            exit 1
        }
        /bin/cp "$APPCAST_SOURCE/$updateName.md" "$SITE/updates/$updateName.md"
    done
    /bin/mkdir -p "$SITE/assets"
    /bin/cp "$ROOT/Resources/AppIcon.svg" "$SITE/assets/OneView.svg"
    cat > "$SITE/index.html" <<HTML
<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>OneView — Every format. One view.</title>
<style>
:root{color-scheme:light dark;font:17px/1.5 -apple-system,BlinkMacSystemFont,sans-serif}body{margin:0;min-height:100vh;display:grid;place-items:center;background:Canvas;color:CanvasText}main{width:min(34rem,calc(100% - 3rem));text-align:center;padding:4rem 0}img{width:7rem;height:7rem}h1{font-size:3.4rem;line-height:1;margin:.8rem 0 .25rem;letter-spacing:-.05em}p{margin:.35rem 0;color:color-mix(in srgb,CanvasText 65%,transparent)}a{display:inline-block;margin-top:1.5rem;padding:.7rem 1.15rem;border-radius:999px;background:#1677ff;color:white;text-decoration:none;font-weight:600}.requirements{font-size:.82rem;margin-top:.75rem}
</style>
<body><main><img src="assets/OneView.svg" alt=""><h1>OneView</h1><p>Every format. One view.</p><a href="releases/latest/OneView-arm64.zip">Download OneView</a><p class="requirements">Apple silicon · macOS 26 or later</p></main></body></html>
HTML
else
    VERSION_DIRECTORIES=("${(@f)$(/usr/bin/find "$SITE/releases" -mindepth 1 \
        -maxdepth 1 -type d -name 'v*' | /usr/bin/sort -Vr)}")
fi

assert_same_file "$ARCHIVE" "$VERSION_DIRECTORY/${ARCHIVE:t}" "versioned archive"
assert_same_file "$CHECKSUM" "$VERSION_DIRECTORY/${CHECKSUM:t}" "versioned checksum"
assert_same_file "$RECEIPT" "$VERSION_DIRECTORY/${RECEIPT:t}" "versioned receipt"
assert_same_file "$NOTES" "$VERSION_DIRECTORY/${NOTES:t}" "versioned release notes"
assert_same_file "$ARCHIVE" "$SITE/releases/latest/${ARCHIVE:t}" "latest archive"
assert_same_file "$CHECKSUM" "$SITE/releases/latest/${CHECKSUM:t}" "latest checksum"
assert_same_file "$RECEIPT" "$SITE/releases/latest/${RECEIPT:t}" "latest receipt"
assert_same_file "$NOTES" "$SITE/releases/latest/${NOTES:t}" "latest release notes"

PREDECESSOR_TAG="$(required_predecessor_value tag string)"
PINNED_PREDECESSOR_DIRECTORY="$SITE/releases/$PREDECESSOR_TAG"
PINNED_PREDECESSOR_ARCHIVE="$PINNED_PREDECESSOR_DIRECTORY/OneView-arm64.zip"
PINNED_PREDECESSOR_RECEIPT="$PINNED_PREDECESSOR_DIRECTORY/ReleaseReceipt.json"
verify_predecessor_receipt \
    "$PINNED_PREDECESSOR_RECEIPT" "$PINNED_PREDECESSOR_ARCHIVE"
PUBLIC_PREDECESSOR_ARCHIVE="$TEMPORARY_ROOT/OneView-arm64.zip"
PUBLIC_PREDECESSOR_RECEIPT="$TEMPORARY_ROOT/predecessor-ReleaseReceipt.json"
download_with_retry \
    "$SITE_URL/releases/$PREDECESSOR_TAG/OneView-arm64.zip" \
    "$PUBLIC_PREDECESSOR_ARCHIVE"
download_with_retry \
    "$SITE_URL/releases/$PREDECESSOR_TAG/ReleaseReceipt.json" \
    "$PUBLIC_PREDECESSOR_RECEIPT"
verify_predecessor_receipt \
    "$PUBLIC_PREDECESSOR_RECEIPT" "$PUBLIC_PREDECESSOR_ARCHIVE"
assert_same_file "$PINNED_PREDECESSOR_ARCHIVE" "$PUBLIC_PREDECESSOR_ARCHIVE" \
    "anonymous predecessor archive"
assert_same_file "$PINNED_PREDECESSOR_RECEIPT" "$PUBLIC_PREDECESSOR_RECEIPT" \
    "anonymous predecessor receipt"
PREDECESSOR_EXTRACTED="$TEMPORARY_ROOT/predecessor"
/bin/mkdir -p "$PREDECESSOR_EXTRACTED"
/usr/bin/ditto -x -k "$PUBLIC_PREDECESSOR_ARCHIVE" "$PREDECESSOR_EXTRACTED"
PREDECESSOR_APP="$PREDECESSOR_EXTRACTED/OneView.app"
UPDATE_ARCHIVE="$SITE/updates/OneView-$VERSION-arm64.zip"
UPDATE_RELEASE_NOTES="$SITE/updates/OneView-$VERSION-arm64.md"
/usr/bin/swift "$ROOT/scripts/verify-update-feed.swift" \
    "$SITE/appcast.xml" "$UPDATE_ARCHIVE" "$ARCHIVE_CANDIDATE" \
    --predecessor "$PREDECESSOR_APP" --release-notes "$UPDATE_RELEASE_NOTES"
"$ROOT/scripts/verify-sparkle-update-integration.sh" --preflight \
    "$PREDECESSOR_APP" "$ARCHIVE_CANDIDATE" "$SITE_URL/appcast.xml"

if [[ "$SITE_PHASE_EXISTS" == 0 ]]; then
    git -C "$SITE" add index.html appcast.xml assets releases updates
    git -C "$SITE" commit -m "release: publish $TAG"
    git -C "$SITE" tag "$TAG"
    git -C "$SITE" push --atomic origin HEAD:main "refs/tags/$TAG"
fi

SITE_COMMIT="$(git -C "$SITE" rev-parse --verify "refs/tags/$TAG")"
SITE_TREE_HASH="$(git -C "$SITE" rev-parse --verify "$SITE_COMMIT^{tree}")"
REMOTE_TAG_SHA="$(git -C "$SITE" ls-remote --refs origin "refs/tags/$TAG" | \
    /usr/bin/awk 'NR == 1 { print $1 }')"
REMOTE_MAIN_SHA="$(git -C "$SITE" ls-remote --refs origin refs/heads/main | \
    /usr/bin/awk 'NR == 1 { print $1 }')"
verify_site_identity "$SITE_COMMIT" "$REMOTE_TAG_SHA" "$REMOTE_MAIN_SHA"
[[ -z "$(git -C "$SITE" status --porcelain)" ]] || {
    print -u2 "generated release site has uncommitted content"
    exit 1
}
print "Accepted exact Pages phase $TAG ($SITE_COMMIT tree $SITE_TREE_HASH)"

# Pages is intentionally pushed while the GitHub release remains a draft. This
# makes the exact public feed available to the real Sparkle engine. A failed
# updater leaves an exact resumable draft + site/tag, never a published release.
PREPUBLISH_APPCAST="$TEMPORARY_ROOT/prepublish-appcast.xml"
PREPUBLISH_UPDATE_ARCHIVE="$TEMPORARY_ROOT/prepublish-update.zip"
PREPUBLISH_RELEASE_NOTES="$TEMPORARY_ROOT/prepublish-update.md"
download_with_retry "$SITE_URL/appcast.xml" "$PREPUBLISH_APPCAST"
download_with_retry "$SITE_URL/updates/OneView-$VERSION-arm64.zip" \
    "$PREPUBLISH_UPDATE_ARCHIVE"
download_with_retry "$SITE_URL/updates/OneView-$VERSION-arm64.md" \
    "$PREPUBLISH_RELEASE_NOTES"
assert_same_file "$ARCHIVE" "$PREPUBLISH_UPDATE_ARCHIVE" "pre-publish update archive"
/usr/bin/swift "$ROOT/scripts/verify-update-feed.swift" \
    "$PREPUBLISH_APPCAST" "$PREPUBLISH_UPDATE_ARCHIVE" "$ARCHIVE_CANDIDATE" \
    --predecessor "$PREDECESSOR_APP" --release-notes "$PREPUBLISH_RELEASE_NOTES"
"$ROOT/scripts/verify-sparkle-update-integration.sh" \
    "$PREDECESSOR_APP" "$ARCHIVE_CANDIDATE" "$SITE_URL/appcast.xml"

if [[ "$ONEVIEW_RELEASE_WAS_PUBLISHED" == 0 ]]; then
    gh release edit "$TAG" --repo "$REPOSITORY" --draft=false --verify-tag
fi
[[ "$(gh release view "$TAG" --repo "$REPOSITORY" --json isImmutable --jq .isImmutable)" == true ]] || {
    print -u2 "published release $TAG is not immutable"
    exit 1
}

PUBLIC_GITHUB_ARCHIVE="$TEMPORARY_ROOT/github.zip"
PUBLIC_GITHUB_CHECKSUM="$TEMPORARY_ROOT/github.sha256"
PUBLIC_GITHUB_RECEIPT="$TEMPORARY_ROOT/github-receipt.json"
PUBLIC_GITHUB_NOTES="$TEMPORARY_ROOT/github-notes.md"
PUBLIC_VERSION_ARCHIVE="$TEMPORARY_ROOT/versioned.zip"
PUBLIC_LATEST_ARCHIVE="$TEMPORARY_ROOT/latest.zip"
PUBLIC_UPDATE_ARCHIVE="$TEMPORARY_ROOT/update.zip"
PUBLIC_UPDATE_RELEASE_NOTES="$TEMPORARY_ROOT/update.md"
SURFACES=(
    "https://github.com/$REPOSITORY/releases/download/$TAG/OneView-arm64.zip"
    "$SITE_URL/releases/$TAG/OneView-arm64.zip"
    "$SITE_URL/releases/latest/OneView-arm64.zip"
    "$SITE_URL/updates/OneView-$VERSION-arm64.zip"
)
DOWNLOADS=(
    "$PUBLIC_GITHUB_ARCHIVE"
    "$PUBLIC_VERSION_ARCHIVE"
    "$PUBLIC_LATEST_ARCHIVE"
    "$PUBLIC_UPDATE_ARCHIVE"
)
for (( index = 1; index <= ${#SURFACES}; index += 1 )); do
    download_with_retry "${SURFACES[$index]}" "${DOWNLOADS[$index]}"
    [[ "$(/usr/bin/stat -f %z "${DOWNLOADS[$index]}")" == "$ARCHIVE_BYTES" ]]
    [[ "$(/usr/bin/shasum -a 256 "${DOWNLOADS[$index]}" | /usr/bin/awk '{print $1}')" == \
        "$ACTUAL_SHA" ]]
done
download_with_retry \
    "https://github.com/$REPOSITORY/releases/download/$TAG/OneView-arm64.zip.sha256" \
    "$PUBLIC_GITHUB_CHECKSUM"
download_with_retry \
    "https://github.com/$REPOSITORY/releases/download/$TAG/ReleaseReceipt.json" \
    "$PUBLIC_GITHUB_RECEIPT"
download_with_retry \
    "https://github.com/$REPOSITORY/releases/download/$TAG/release-notes.md" \
    "$PUBLIC_GITHUB_NOTES"
PUBLIC_APPCAST="$TEMPORARY_ROOT/appcast.xml"
PUBLIC_VERSION_CHECKSUM="$TEMPORARY_ROOT/versioned.sha256"
PUBLIC_LATEST_CHECKSUM="$TEMPORARY_ROOT/latest.sha256"
PUBLIC_RECEIPT="$TEMPORARY_ROOT/ReleaseReceipt.json"
download_with_retry "$SITE_URL/appcast.xml" "$PUBLIC_APPCAST"
download_with_retry \
    "$SITE_URL/updates/OneView-$VERSION-arm64.md" "$PUBLIC_UPDATE_RELEASE_NOTES"
download_with_retry "$SITE_URL/releases/$TAG/OneView-arm64.zip.sha256" "$PUBLIC_VERSION_CHECKSUM"
download_with_retry "$SITE_URL/releases/latest/OneView-arm64.zip.sha256" "$PUBLIC_LATEST_CHECKSUM"
download_with_retry "$SITE_URL/releases/$TAG/ReleaseReceipt.json" "$PUBLIC_RECEIPT"
for publicChecksum in \
    "$PUBLIC_GITHUB_CHECKSUM" "$PUBLIC_VERSION_CHECKSUM" "$PUBLIC_LATEST_CHECKSUM"; do
    [[ "$(/usr/bin/awk 'NR == 1 { print $1 }' "$publicChecksum")" == "$ACTUAL_SHA" ]]
done
RECEIPT_SHA="$(/usr/bin/shasum -a 256 "$RECEIPT" | /usr/bin/awk '{print $1}')"
NOTES_SHA="$(/usr/bin/shasum -a 256 "$NOTES" | /usr/bin/awk '{print $1}')"
for publicReceipt in "$PUBLIC_GITHUB_RECEIPT" "$PUBLIC_RECEIPT"; do
    [[ "$(/usr/bin/shasum -a 256 "$publicReceipt" | /usr/bin/awk '{print $1}')" == \
        "$RECEIPT_SHA" ]]
done
[[ "$(/usr/bin/shasum -a 256 "$PUBLIC_GITHUB_NOTES" | /usr/bin/awk '{print $1}')" == \
    "$NOTES_SHA" ]]
EXTRACTED="$TEMPORARY_ROOT/published"
/bin/mkdir -p "$EXTRACTED"
/usr/bin/ditto -x -k "$PUBLIC_LATEST_ARCHIVE" "$EXTRACTED"
"$ROOT/scripts/verify-app.sh" --policy=notarized "$EXTRACTED/OneView.app"
/usr/bin/swift "$ROOT/scripts/verify-update-feed.swift" \
    "$PUBLIC_APPCAST" "$PUBLIC_UPDATE_ARCHIVE" \
    "$EXTRACTED/OneView.app" --predecessor "$PREDECESSOR_APP" \
    --release-notes "$PUBLIC_UPDATE_RELEASE_NOTES"
echo "Published and anonymously verified $TAG on every release surface"
