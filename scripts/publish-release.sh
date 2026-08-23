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

expected_prerelease() {
    [[ "$RELEASE_ROLE" == bootstrapPredecessor ]] && print true || print false
}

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

verify_release_notes_receipt() {
    local receipt="$1" notes="$2"
    [[ -f "$notes" && \
       "$(/usr/bin/plutil -extract releaseNotesName raw "$receipt")" == "${notes:t}" && \
       "$(/usr/bin/plutil -extract releaseNotesBytes raw "$receipt")" == \
           "$(/usr/bin/stat -f %z "$notes")" && \
       "$(/usr/bin/plutil -extract releaseNotesSHA256 raw "$receipt")" == \
           "$(sha256_file "$notes")" ]] || {
        print -u2 "release notes receipt does not match its exact source artifact"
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

validate_bootstrap_inventory() {
    local current_tag="$1" release_tags="$2" site_tags="$3" version_tags="$4"
    local value
    for value in ${(f)release_tags} ${(f)site_tags} ${(f)version_tags}; do
        [[ -z "$value" || "$value" == "$current_tag" ]] || {
            print -u2 "bootstrap predecessor requires an empty public release history; found $value"
            return 1
        }
    done
}

assert_bootstrap_release_history() {
    local site="$1"
    local release_tags site_tags version_tags
    release_tags="$(gh api --paginate \
        "repos/$REPOSITORY/releases?per_page=100" --jq '.[].tag_name')"
    site_tags="$(git -C "$site" ls-remote --tags --refs origin | \
        /usr/bin/awk '{ sub("refs/tags/", "", $2); print $2 }')"
    version_tags="$(/usr/bin/find "$site/releases" -mindepth 1 -maxdepth 1 \
        -type d -name 'v*' -exec /usr/bin/basename {} \; 2>/dev/null || true)"
    validate_bootstrap_inventory "$TAG" "$release_tags" "$site_tags" "$version_tags"
}

verify_predecessor_receipt() {
    local receipt="$1" archive="$2"
    local expected_tag expected_role expected_version expected_build expected_sha
    expected_tag="$(required_predecessor_value tag string)"
    expected_role="$(required_predecessor_value releaseRole string)"
    expected_version="$(required_predecessor_value marketingVersion string)"
    expected_build="$(required_predecessor_value buildNumber integer)"
    expected_sha="$(required_predecessor_value archiveSHA256 string)"
    [[ -f "$receipt" && -f "$archive" ]] || {
        print -u2 "required predecessor artifacts are missing"
        return 1
    }
    [[ "$(sha256_file "$archive")" == "$expected_sha" && \
       "$(/usr/bin/plutil -extract schemaVersion raw "$receipt")" == 2 && \
       "$(/usr/bin/plutil -extract releaseTag raw "$receipt")" == "$expected_tag" && \
       "$(/usr/bin/plutil -extract releaseRole raw "$receipt")" == "$expected_role" && \
       "$(/usr/bin/plutil -extract version raw "$receipt")" == "$expected_version" && \
       "$(/usr/bin/plutil -extract buildNumber raw "$receipt")" == "$expected_build" && \
       "$(/usr/bin/plutil -extract archiveSHA256 raw "$receipt")" == "$expected_sha" && \
       "$(/usr/bin/plutil -extract archiveName raw "$receipt")" == "${archive:t}" && \
       "$(/usr/bin/plutil -extract archiveBytes raw "$receipt")" == \
           "$(/usr/bin/stat -f %z "$archive")" && \
       "$(/usr/bin/plutil -extract minimumSystemVersion raw "$receipt")" == \
           "$(manifest_value minimumSystemVersion string)" && \
       "$(/usr/bin/plutil -extract architectures.0 raw "$receipt")" == \
           "$(manifest_value architecture string)" && \
       "$(/usr/bin/plutil -extract notaryStatus raw "$receipt")" == Accepted && \
       "$(/usr/bin/plutil -extract signingTeamIdentifier raw "$receipt")" == \
           "$(manifest_value signingTeamIdentifier string)" ]] || {
        print -u2 "public predecessor does not match the exact manifest pin"
        return 1
    }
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
       "$(/usr/bin/plutil -extract prerelease raw "$json")" == "$(expected_prerelease)" && \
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
        local -a create_arguments
        create_arguments=(
            "$TAG" --repo "$REPOSITORY" --draft --target "$PUBLIC_RELEASE_TARGET"
            --title "OneView $VERSION" --notes-file "$NOTES"
        )
        [[ "$(expected_prerelease)" == false ]] || create_arguments+=(--prerelease)
        gh release create "${create_arguments[@]}"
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

assert_bootstrap_channel_empty() {
    local site="$1"
    [[ ! -e "$site/appcast.xml" && ! -e "$site/releases/latest" ]] || {
        print -u2 "bootstrap predecessor cannot replace an existing stable channel"
        return 1
    }
}

stage_bootstrap_version() {
    local site="$1" version_directory="$2"
    assert_bootstrap_channel_empty "$site" || return
    [[ ! -e "$version_directory" ]] || {
        print -u2 "unowned bootstrap content already exists at releases/$TAG"
        return 1
    }
    /bin/mkdir -p "$version_directory"
    /bin/cp "$ARCHIVE" "$CHECKSUM" "$RECEIPT" "$NOTES" "$version_directory/"
}

publish_bootstrap_release() {
    local site="$1" version_directory="$2" site_phase_exists="$3"
    assert_bootstrap_channel_empty "$site" || return
    if [[ "$site_phase_exists" == 0 ]]; then
        stage_bootstrap_version "$site" "$version_directory" || return
        git -C "$site" add "releases/$TAG"
        git -C "$site" commit -m "release: publish bootstrap predecessor $TAG"
        git -C "$site" tag "$TAG"
        git -C "$site" push --atomic origin HEAD:main "refs/tags/$TAG"
    fi
    assert_same_file "$ARCHIVE" "$version_directory/${ARCHIVE:t}" \
        "bootstrap versioned archive"
    assert_same_file "$CHECKSUM" "$version_directory/${CHECKSUM:t}" \
        "bootstrap versioned checksum"
    assert_same_file "$RECEIPT" "$version_directory/${RECEIPT:t}" \
        "bootstrap versioned receipt"
    assert_same_file "$NOTES" "$version_directory/${NOTES:t}" \
        "bootstrap versioned release notes"

    local site_commit remote_tag remote_main
    site_commit="$(git -C "$site" rev-parse --verify "refs/tags/$TAG")"
    remote_tag="$(git -C "$site" ls-remote --refs origin "refs/tags/$TAG" | \
        /usr/bin/awk 'NR == 1 { print $1 }')"
    remote_main="$(git -C "$site" ls-remote --refs origin refs/heads/main | \
        /usr/bin/awk 'NR == 1 { print $1 }')"
    verify_site_identity "$site_commit" "$remote_tag" "$remote_main"
    [[ -z "$(git -C "$site" status --porcelain)" ]] || {
        print -u2 "bootstrap release site has uncommitted content"
        return 1
    }

    if [[ "$ONEVIEW_RELEASE_WAS_PUBLISHED" == 0 ]]; then
        assert_bootstrap_release_history "$site"
        gh release edit "$TAG" --repo "$REPOSITORY" --draft=false --verify-tag
    fi
    [[ "$(gh release view "$TAG" --repo "$REPOSITORY" \
        --json isImmutable,isPrerelease --jq '.isImmutable and .isPrerelease')" == true ]] || {
        print -u2 "bootstrap release $TAG is not an immutable prerelease"
        return 1
    }

    local github_archive github_checksum github_receipt github_notes
    local site_archive site_checksum site_receipt site_notes extracted
    github_archive="$TEMPORARY_ROOT/bootstrap-github.zip"
    github_checksum="$TEMPORARY_ROOT/bootstrap-github.sha256"
    github_receipt="$TEMPORARY_ROOT/bootstrap-github-receipt.json"
    github_notes="$TEMPORARY_ROOT/bootstrap-github-notes.md"
    site_archive="$TEMPORARY_ROOT/bootstrap-site.zip"
    site_checksum="$TEMPORARY_ROOT/bootstrap-site.sha256"
    site_receipt="$TEMPORARY_ROOT/bootstrap-site-receipt.json"
    site_notes="$TEMPORARY_ROOT/bootstrap-site-notes.md"
    download_with_retry \
        "https://github.com/$REPOSITORY/releases/download/$TAG/${ARCHIVE:t}" \
        "$github_archive"
    download_with_retry \
        "https://github.com/$REPOSITORY/releases/download/$TAG/${CHECKSUM:t}" \
        "$github_checksum"
    download_with_retry \
        "https://github.com/$REPOSITORY/releases/download/$TAG/${RECEIPT:t}" \
        "$github_receipt"
    download_with_retry \
        "https://github.com/$REPOSITORY/releases/download/$TAG/${NOTES:t}" \
        "$github_notes"
    download_with_retry "$SITE_URL/releases/$TAG/${ARCHIVE:t}" "$site_archive"
    download_with_retry "$SITE_URL/releases/$TAG/${CHECKSUM:t}" "$site_checksum"
    download_with_retry "$SITE_URL/releases/$TAG/${RECEIPT:t}" "$site_receipt"
    download_with_retry "$SITE_URL/releases/$TAG/${NOTES:t}" "$site_notes"
    for public_archive in "$github_archive" "$site_archive"; do
        assert_same_file "$ARCHIVE" "$public_archive" "public bootstrap archive"
    done
    for public_checksum in "$github_checksum" "$site_checksum"; do
        assert_same_file "$CHECKSUM" "$public_checksum" "public bootstrap checksum"
    done
    for public_receipt in "$github_receipt" "$site_receipt"; do
        assert_same_file "$RECEIPT" "$public_receipt" "public bootstrap receipt"
    done
    for public_notes in "$github_notes" "$site_notes"; do
        assert_same_file "$NOTES" "$public_notes" "public bootstrap release notes"
    done
    extracted="$TEMPORARY_ROOT/bootstrap-extracted"
    /bin/mkdir -p "$extracted"
    /usr/bin/ditto -x -k "$site_archive" "$extracted"
    "$ROOT/scripts/verify-app.sh" --policy=notarized "$extracted/OneView.app"
    print "Published immutable bootstrap predecessor $TAG without stable latest or appcast"
}

self_test_manifest_contract() {
    local fixture original_manifest stable_manifest bootstrap_manifest missing_notes_manifest
    local predecessor_archive predecessor_receipt predecessor_sha
    fixture="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-release-manifest.XXXXXX")"
    original_manifest="$ONEVIEW_RELEASE_MANIFEST"
    stable_manifest="$fixture/stable.json"
    bootstrap_manifest="$fixture/bootstrap.json"
    missing_notes_manifest="$fixture/missing-notes.json"
    /bin/cp "$original_manifest" "$stable_manifest"
    ONEVIEW_RELEASE_MANIFEST="$stable_manifest"
    validate_release_manifest
    if validate_release_publication_contract >/dev/null 2>&1; then
        print -u2 "manifest self-test accepted an unpinned stable publication"
        return 1
    fi
    predecessor_archive="$fixture/OneView-arm64.zip"
    predecessor_receipt="$fixture/ReleaseReceipt.json"
    print -rn predecessor > "$predecessor_archive"
    predecessor_sha="$(sha256_file "$predecessor_archive")"
    /usr/bin/plutil -insert requiredPredecessor.archiveSHA256 -string \
        "$predecessor_sha" "$stable_manifest"
    validate_release_publication_contract
    cat > "$predecessor_receipt" <<JSON
{"schemaVersion":2,"releaseTag":"v0.9.0-bootstrap.1","releaseRole":"bootstrapPredecessor","version":"0.9.0","buildNumber":1,"archiveName":"OneView-arm64.zip","archiveBytes":11,"archiveSHA256":"$predecessor_sha","minimumSystemVersion":"26.0","architectures":["arm64"],"notaryStatus":"Accepted","signingTeamIdentifier":"M94V58FCVP"}
JSON
    verify_predecessor_receipt "$predecessor_receipt" "$predecessor_archive"
    print -rn changed >> "$predecessor_archive"
    if verify_predecessor_receipt \
        "$predecessor_receipt" "$predecessor_archive" >/dev/null 2>&1; then
        print -u2 "manifest self-test accepted a predecessor outside its archive pin"
        return 1
    fi
    print -rn predecessor > "$predecessor_archive"

    /bin/cp "$stable_manifest" "$missing_notes_manifest"
    /usr/bin/plutil -replace marketingVersion -string 1.0.1 "$missing_notes_manifest"
    /usr/bin/plutil -replace releaseTag -string v1.0.1 "$missing_notes_manifest"
    ONEVIEW_RELEASE_MANIFEST="$missing_notes_manifest"
    if validate_release_manifest >/dev/null 2>&1; then
        print -u2 "manifest self-test accepted a release without source-owned notes"
        return 1
    fi
    ONEVIEW_RELEASE_MANIFEST="$stable_manifest"

    /usr/bin/python3 - "$stable_manifest" "$bootstrap_manifest" <<'PY'
import json
import sys

source, destination = sys.argv[1:]
manifest = json.load(open(source, encoding="utf-8"))
manifest["marketingVersion"] = "0.9.0"
manifest["buildNumber"] = 1
manifest["releaseTag"] = "v0.9.0-bootstrap.1"
manifest["releaseRole"] = "bootstrapPredecessor"
manifest.pop("requiredPredecessor", None)
json.dump(manifest, open(destination, "w", encoding="utf-8"))
PY
    ONEVIEW_RELEASE_MANIFEST="$bootstrap_manifest"
    validate_release_publication_contract
    /usr/bin/plutil -replace buildNumber -integer 2 "$bootstrap_manifest"
    if validate_release_manifest >/dev/null 2>&1; then
        print -u2 "manifest self-test accepted a reusable bootstrap identity"
        return 1
    fi
    ONEVIEW_RELEASE_MANIFEST="$original_manifest"
    /bin/rm -rf "$fixture"
}

self_test_publication_state() {
    self_test_manifest_contract
    local fixture
    fixture="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-publication.XXXXXX")"
    trap '/bin/rm -rf "$fixture"' EXIT
    /bin/mkdir -p "$fixture/bin" "$fixture/remote-assets"

    REPOSITORY=fixture/OneView-Releases
    TAG=v1.0.0
    VERSION=1.0.0
    RELEASE_ROLE=stable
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
    cat > "$fixture/release-notes-receipt.json" <<JSON
{"releaseNotesName":"${NOTES:t}","releaseNotesBytes":$(/usr/bin/stat -f %z "$NOTES"),"releaseNotesSHA256":"$(sha256_file "$NOTES")"}
JSON
    verify_release_notes_receipt "$fixture/release-notes-receipt.json" "$NOTES"
    /usr/bin/plutil -replace releaseNotesSHA256 -string \
        0000000000000000000000000000000000000000000000000000000000000000 \
        "$fixture/release-notes-receipt.json"
    if verify_release_notes_receipt \
        "$fixture/release-notes-receipt.json" "$NOTES" >/dev/null 2>&1; then
        print -u2 "publication self-test accepted release notes outside their receipt"
        return 1
    fi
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

    RELEASE_ROLE=bootstrapPredecessor
    /usr/bin/sed 's/"prerelease":false/"prerelease":true/' \
        "$fixture/release.json" > "$fixture/bootstrap-release.json"
    verify_release_metadata "$fixture/bootstrap-release.json"
    if verify_release_metadata "$fixture/release.json" >/dev/null 2>&1; then
        print -u2 "publication self-test accepted a bootstrap release as stable metadata"
        return 1
    fi
    RELEASE_ROLE=stable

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
    validate_bootstrap_inventory v0.9.0-bootstrap.1 '' '' ''
    validate_bootstrap_inventory v0.9.0-bootstrap.1 \
        v0.9.0-bootstrap.1 v0.9.0-bootstrap.1 v0.9.0-bootstrap.1
    if validate_bootstrap_inventory v0.9.0-bootstrap.1 \
        v0.9.0-bootstrap.1 v1.0.0 '' >/dev/null 2>&1; then
        print -u2 "publication self-test accepted bootstrap over existing history"
        return 1
    fi
    /bin/mkdir -p "$fixture/site"
    TAG=v0.9.0-bootstrap.1
    stage_bootstrap_version \
        "$fixture/site" "$fixture/site/releases/$TAG"
    [[ -d "$fixture/site/releases/$TAG" && \
       ! -e "$fixture/site/releases/latest" && ! -e "$fixture/site/appcast.xml" ]] || {
        print -u2 "publication self-test staged bootstrap into the stable channel"
        return 1
    }
    /usr/bin/touch "$fixture/site/appcast.xml"
    if stage_bootstrap_version \
        "$fixture/site" "$fixture/site/releases/another" >/dev/null 2>&1; then
        print -u2 "publication self-test allowed bootstrap to replace an appcast"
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
assert_release_tag "$(git -C "$ROOT" describe --tags --exact-match HEAD 2>/dev/null || true)"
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
