self_test_manifest_contract() {
    local fixture original_manifest stable_manifest bootstrap_manifest missing_notes_manifest
    local predecessor_archive predecessor_receipt predecessor_sha
    fixture="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-release-manifest.XXXXXX")"
    original_manifest="$ONEVIEW_RELEASE_MANIFEST"
    stable_manifest="$fixture/stable.json"
    bootstrap_manifest="$fixture/bootstrap.json"
    missing_notes_manifest="$fixture/missing-notes.json"
    /usr/bin/python3 - "$original_manifest" "$stable_manifest" <<'PYTHON'
import json
import sys

source, destination = sys.argv[1:]
manifest = json.load(open(source, encoding="utf-8"))
manifest["marketingVersion"] = "1.0.0"
manifest["buildNumber"] = 2
manifest["releaseTag"] = "v1.0.0"
manifest["releaseRole"] = "stable"
manifest["requiredPredecessor"] = {
    "tag": "v0.9.0-bootstrap.1",
    "releaseRole": "bootstrapPredecessor",
    "marketingVersion": "0.9.0",
    "buildNumber": 1,
}
json.dump(manifest, open(destination, "w", encoding="utf-8"))
PYTHON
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
