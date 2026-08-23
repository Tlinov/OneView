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
