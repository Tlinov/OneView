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
