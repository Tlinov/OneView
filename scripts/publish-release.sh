#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"
MODE="${1:---dry-run}"
OUTPUT="$ROOT/Build/Releases"
ARCHIVE="$OUTPUT/OneView-arm64.zip"
CHECKSUM="$ARCHIVE.sha256"
RECEIPT="$OUTPUT/ReleaseReceipt.json"
VERSION="$(manifest_value marketingVersion string)"
TAG="v$VERSION"
REPOSITORY="$(manifest_value releaseRepository string)"
SITE_URL="$(manifest_value sparkleFeedURL string)"
SITE_URL="${SITE_URL%/appcast.xml}"
PUBLIC_RELEASE_TARGET=main

sha256_file() {
    /usr/bin/shasum -a 256 "$1" | /usr/bin/awk '{print $1}'
}

assert_same_file() {
    local expected="$1" actual="$2" label="$3"
    [[ -f "$actual" ]] || {
        print -u2 "$label is missing: $actual"
        return 1
    }
    [[ "$(/usr/bin/stat -f %z "$actual")" == "$(/usr/bin/stat -f %z "$expected")" && \
       "$(sha256_file "$actual")" == "$(sha256_file "$expected")" ]] || {
        print -u2 "$label does not match the exact release input"
        return 1
    }
}

download_with_retry() {
    local url="$1" destination="$2"
    for _ in {1..60}; do
        if /usr/bin/curl --fail --location --silent --show-error "$url" -o "$destination"; then
            return 0
        fi
        /bin/sleep 5
    done
    print -u2 "public download did not become available: $url"
    return 1
}

verify_site_identity() {
    local expected_commit="$1" remote_tag="$2" remote_main="$3"
    [[ -n "$expected_commit" && "$remote_tag" == "$expected_commit" && \
       "$remote_main" == "$expected_commit" ]] || {
        print -u2 "public Pages branch and tag do not identify the exact generated site commit"
        return 1
    }
}

classify_site_tag() {
    local release_published="$1" tag_sha="$2" main_sha="$3" has_site_tree="$4"
    if [[ -z "$tag_sha" ]]; then
        [[ "$release_published" == 0 ]] || {
            print -u2 "published GitHub release has no matching immutable Pages tag"
            return 1
        }
        print missing
    elif [[ "$has_site_tree" == 1 ]]; then
        print completed
    elif [[ "$release_published" == 0 && "$tag_sha" == "$main_sha" ]]; then
        # gh creates this provisional tag together with a draft. Draft tags are
        # mutable; the publication transaction replaces it with the exact Pages
        # commit before the release becomes immutable.
        print provisional
    else
        print -u2 "public release tag exists but does not identify this exact site"
        return 1
    fi
}

release_api_json() {
    local destination="$1" diagnostic="$2"
    if gh api -H 'X-GitHub-Api-Version: 2026-03-10' \
        "repos/$REPOSITORY/releases/tags/$TAG" > "$destination" 2> "$diagnostic"; then
        return 0
    fi
    if /usr/bin/grep -Eq 'HTTP 404|Not Found' "$diagnostic"; then
        return 4
    fi
    /bin/cat "$diagnostic" >&2
    return 1
}

verify_release_metadata() {
    local json="$1"
    local expected_notes actual_notes
    expected_notes="$(<"$NOTES")"
    actual_notes="$(/usr/bin/plutil -extract body raw "$json")"
    [[ "$(/usr/bin/plutil -extract tag_name raw "$json")" == "$TAG" && \
       "$(/usr/bin/plutil -extract name raw "$json")" == "OneView $VERSION" && \
       "$(/usr/bin/plutil -extract target_commitish raw "$json")" == "$PUBLIC_RELEASE_TARGET" && \
       "$(/usr/bin/plutil -extract prerelease raw "$json")" == false && \
       "$actual_notes" == "$expected_notes" ]] || {
        print -u2 "existing GitHub release metadata does not match the exact candidate"
        return 1
    }
}

verify_or_complete_draft_assets() {
    local json="$1" allow_upload="$2"
    local count index name identifier expected downloaded
    typeset -A expected_paths seen
    expected_paths=(
        "${ARCHIVE:t}" "$ARCHIVE"
        "${CHECKSUM:t}" "$CHECKSUM"
        "${RECEIPT:t}" "$RECEIPT"
        "${NOTES:t}" "$NOTES"
    )
    count="$(/usr/bin/plutil -extract assets raw "$json")"
    for (( index = 0; index < count; index += 1 )); do
        name="$(/usr/bin/plutil -extract "assets.$index.name" raw "$json")"
        identifier="$(/usr/bin/plutil -extract "assets.$index.id" raw "$json")"
        expected="${expected_paths[$name]:-}"
        [[ -n "$expected" && -z "${seen[$name]:-}" ]] || {
            print -u2 "existing GitHub draft has an unexpected or duplicate asset: $name"
            return 1
        }
        downloaded="$TEMPORARY_ROOT/github-asset-$index"
        gh api -H 'Accept: application/octet-stream' \
            "repos/$REPOSITORY/releases/assets/$identifier" > "$downloaded"
        assert_same_file "$expected" "$downloaded" "GitHub draft asset $name" || return
        seen[$name]=1
    done

    for name expected in ${(kv)expected_paths}; do
        if [[ -z "${seen[$name]:-}" ]]; then
            [[ "$allow_upload" == 1 ]] || {
                print -u2 "published GitHub release is missing asset: $name"
                return 1
            }
            gh release upload "$TAG" "$expected" --repo "$REPOSITORY"
        fi
    done
}

ensure_exact_github_release() {
    local json="$TEMPORARY_ROOT/github-release.json"
    local diagnostic="$TEMPORARY_ROOT/github-release.error"
    local state
    if release_api_json "$json" "$diagnostic"; then
        state=existing
    else
        local result=$?
        [[ "$result" == 4 ]] || return "$result"
        gh release create "$TAG" --repo "$REPOSITORY" --draft \
            --target "$PUBLIC_RELEASE_TARGET" --title "OneView $VERSION" --notes-file "$NOTES"
        release_api_json "$json" "$diagnostic"
        state=created
    fi

    verify_release_metadata "$json" || return
    ONEVIEW_RELEASE_WAS_PUBLISHED=0
    [[ "$(/usr/bin/plutil -extract draft raw "$json")" == true ]] || \
        ONEVIEW_RELEASE_WAS_PUBLISHED=1
    verify_or_complete_draft_assets \
        "$json" "$(( 1 - ONEVIEW_RELEASE_WAS_PUBLISHED ))" || return

    # Uploads are individually resumable. Only an exact four-asset set advances
    # the transaction to the Pages phase.
    release_api_json "$json" "$diagnostic" || return
    verify_release_metadata "$json" || return
    verify_or_complete_draft_assets "$json" 0 || return
    if [[ "$state" == created ]]; then
        print "Created exact draft $TAG"
    else
        print "Accepted exact existing release phase $TAG"
    fi
}

self_test_publication_state() {
    local fixture
    fixture="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-publication.XXXXXX")"
    trap '/bin/rm -rf "$fixture"' EXIT
    /bin/mkdir -p "$fixture/bin" "$fixture/remote-assets"

    REPOSITORY=fixture/OneView-Releases
    TAG=v1.0.0
    VERSION=1.0.0
    CURRENT_COMMIT=0123456789012345678901234567890123456789
    PUBLIC_RELEASE_TARGET=main
    TEMPORARY_ROOT="$fixture"
    ARCHIVE="$fixture/OneView-arm64.zip"
    CHECKSUM="$fixture/OneView-arm64.zip.sha256"
    RECEIPT="$fixture/ReleaseReceipt.json"
    NOTES="$fixture/release-notes.md"
    print -rn archive > "$ARCHIVE"
    print -rn checksum > "$CHECKSUM"
    print -rn receipt > "$RECEIPT"
    print -rn notes > "$NOTES"
    /bin/cp "$ARCHIVE" "$fixture/remote-assets/1"
    /bin/cp "$CHECKSUM" "$fixture/remote-assets/2"
    /bin/cp "$RECEIPT" "$fixture/remote-assets/3"
    /bin/cp "$NOTES" "$fixture/remote-assets/4"
    cat > "$fixture/bin/gh" <<'GH'
#!/bin/zsh
if [[ "$1" == api && "${argv[-1]}" == */releases/assets/* ]]; then
    /bin/cat "$ONEVIEW_FAKE_ASSETS/${argv[-1]:t}"
    exit
fi
if [[ "$1" == release && "$2" == upload ]]; then
    print -r -- "${4:t}" >> "$ONEVIEW_FAKE_UPLOADS"
    exit
fi
print -u2 "unexpected fake gh invocation: $*"
exit 90
GH
    /bin/chmod +x "$fixture/bin/gh"
    local previous_path="$PATH"
    PATH="$fixture/bin:$PATH"
    export ONEVIEW_FAKE_ASSETS="$fixture/remote-assets"
    export ONEVIEW_FAKE_UPLOADS="$fixture/uploads"

    cat > "$fixture/release.json" <<JSON
{"tag_name":"$TAG","name":"OneView $VERSION","target_commitish":"$PUBLIC_RELEASE_TARGET","body":"notes","draft":true,"prerelease":false,"assets":[
{"name":"${ARCHIVE:t}","id":1},{"name":"${CHECKSUM:t}","id":2},
{"name":"${RECEIPT:t}","id":3},{"name":"${NOTES:t}","id":4}]}
JSON
    verify_release_metadata "$fixture/release.json"
    verify_or_complete_draft_assets "$fixture/release.json" 0

    print -rn wrong > "$fixture/remote-assets/1"
    if verify_or_complete_draft_assets "$fixture/release.json" 0 >/dev/null 2>&1; then
        print -u2 "publication self-test accepted a mismatched draft asset"
        return 1
    fi
    /bin/cp "$ARCHIVE" "$fixture/remote-assets/1"
    /usr/bin/sed 's/"target_commitish":"[^"]*"/"target_commitish":"wrong"/' \
        "$fixture/release.json" > "$fixture/wrong-metadata.json"
    if verify_release_metadata "$fixture/wrong-metadata.json" >/dev/null 2>&1; then
        print -u2 "publication self-test accepted mismatched release metadata"
        return 1
    fi
    /usr/bin/sed 's/"ReleaseReceipt.json","id":3/"OneView-arm64.zip","id":3/' \
        "$fixture/release.json" > "$fixture/duplicate.json"
    if verify_or_complete_draft_assets "$fixture/duplicate.json" 0 >/dev/null 2>&1; then
        print -u2 "publication self-test accepted a duplicate draft asset"
        return 1
    fi
    /usr/bin/python3 - "$fixture/release.json" "$fixture/missing.json" <<'PY'
import json
import sys

source, destination = sys.argv[1:]
release = json.load(open(source, encoding="utf-8"))
release["assets"] = [
    asset for asset in release["assets"] if asset["name"] != "release-notes.md"
]
json.dump(release, open(destination, "w", encoding="utf-8"))
PY
    verify_or_complete_draft_assets "$fixture/missing.json" 1
    [[ "$(<"$fixture/uploads")" == "${NOTES:t}" ]] || {
        print -u2 "publication self-test did not resume a missing draft asset"
        return 1
    }
    if verify_or_complete_draft_assets "$fixture/missing.json" 0 >/dev/null 2>&1; then
        print -u2 "publication self-test accepted a published release with a missing asset"
        return 1
    fi
    verify_site_identity abc abc abc
    if verify_site_identity abc wrong abc >/dev/null 2>&1 || \
       verify_site_identity abc abc wrong >/dev/null 2>&1; then
        print -u2 "publication self-test accepted a mismatched Pages/tag phase"
        return 1
    fi
    [[ "$(classify_site_tag 0 '' abc 0)" == missing ]]
    [[ "$(classify_site_tag 0 abc abc 0)" == provisional ]]
    [[ "$(classify_site_tag 0 def abc 1)" == completed ]]
    if classify_site_tag 1 '' abc 0 >/dev/null 2>&1 || \
       classify_site_tag 0 def abc 0 >/dev/null 2>&1; then
        print -u2 "publication self-test accepted a mismatched release tag state"
        return 1
    fi

    PATH="$previous_path"
    unset ONEVIEW_FAKE_ASSETS ONEVIEW_FAKE_UPLOADS
    trap - EXIT
    /bin/rm -rf "$fixture"
    print "Publication exact-state self-test passed"
}

if [[ "$MODE" == --self-test ]]; then
    self_test_publication_state
    exit
fi

validate_release_manifest
[[ -f "$ARCHIVE" && -f "$CHECKSUM" && -f "$RECEIPT" ]] || {
    print -u2 "notarized release artifacts are incomplete in $OUTPUT"
    exit 2
}
EXPECTED_SHA="$(/usr/bin/plutil -extract archiveSHA256 raw "$RECEIPT")"
ACTUAL_SHA="$(/usr/bin/shasum -a 256 "$ARCHIVE" | /usr/bin/awk '{print $1}')"
ARCHIVE_BYTES="$(/usr/bin/stat -f %z "$ARCHIVE")"
CURRENT_COMMIT="$(git -C "$ROOT" rev-parse --verify HEAD)"
[[ "$(/usr/bin/plutil -extract schemaVersion raw "$RECEIPT")" == 1 ]]
[[ "$EXPECTED_SHA" == "$ACTUAL_SHA" ]]
[[ "$(/usr/bin/awk 'NR == 1 { print $1 }' "$CHECKSUM")" == "$ACTUAL_SHA" ]]
[[ "$(/usr/bin/awk 'NR == 1 { print $2 }' "$CHECKSUM")" == "${ARCHIVE:t}" ]]
[[ "$(/usr/bin/plutil -extract version raw "$RECEIPT")" == "$VERSION" ]]
[[ "$(/usr/bin/plutil -extract buildNumber raw "$RECEIPT")" == "$(manifest_value buildNumber integer)" ]]
[[ "$(/usr/bin/plutil -extract sourceCommit raw "$RECEIPT")" == "$CURRENT_COMMIT" ]]
[[ "$(/usr/bin/plutil -extract archiveName raw "$RECEIPT")" == "${ARCHIVE:t}" ]]
[[ "$(/usr/bin/plutil -extract archiveBytes raw "$RECEIPT")" == "$ARCHIVE_BYTES" ]]
[[ "$(/usr/bin/plutil -extract minimumSystemVersion raw "$RECEIPT")" == \
    "$(manifest_value minimumSystemVersion string)" ]]
[[ "$(/usr/bin/plutil -extract notaryStatus raw "$RECEIPT")" == Accepted ]]
[[ "$(/usr/bin/plutil -extract signingTeamIdentifier raw "$RECEIPT")" == "$(manifest_value signingTeamIdentifier string)" ]]
[[ "$(/usr/bin/plutil -extract architectures.0 raw "$RECEIPT")" == "$(manifest_value architecture string)" ]]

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
[[ "$(git -C "$ROOT" describe --tags --exact-match HEAD 2>/dev/null || true)" == "$TAG" ]] || {
    print -u2 "publication commit must carry exact tag $TAG"
    exit 2
}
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

NOTES="$OUTPUT/release-notes.md"
[[ -f "$NOTES" ]] || print -- "OneView $VERSION" > "$NOTES"
ensure_exact_github_release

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

PREDECESSOR_APP=""
if (( ${#VERSION_DIRECTORIES} > 1 )); then
    PREDECESSOR_ARCHIVE="${VERSION_DIRECTORIES[2]}/OneView-arm64.zip"
    PREDECESSOR_EXTRACTED="$TEMPORARY_ROOT/predecessor"
    /bin/mkdir -p "$PREDECESSOR_EXTRACTED"
    /usr/bin/ditto -x -k "$PREDECESSOR_ARCHIVE" "$PREDECESSOR_EXTRACTED"
    PREDECESSOR_APP="$PREDECESSOR_EXTRACTED/OneView.app"
fi
UPDATE_ARCHIVE="$SITE/updates/OneView-$VERSION-arm64.zip"
UPDATE_RELEASE_NOTES="$SITE/updates/OneView-$VERSION-arm64.md"
if [[ -n "$PREDECESSOR_APP" ]]; then
    /usr/bin/swift "$ROOT/scripts/verify-update-feed.swift" \
        "$SITE/appcast.xml" "$UPDATE_ARCHIVE" "$ARCHIVE_CANDIDATE" \
        --predecessor "$PREDECESSOR_APP" --release-notes "$UPDATE_RELEASE_NOTES"
else
    print -u2 "a notarized OneView predecessor is required for the real Sparkle update gate"
    exit 2
fi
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
