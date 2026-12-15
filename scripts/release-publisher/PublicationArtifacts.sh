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
    local current_number value number
    current_number="$(bootstrap_number_from_tag "$current_tag")" || return 1
    local -a releases sites versions
    releases=("${(@f)release_tags}")
    sites=("${(@f)site_tags}")
    versions=("${(@f)version_tags}")
    typeset -A release_set site_set version_set all_previous

    local label index
    for index in 1 2 3; do
        local -a selected
        case "$index" in
            1) label=release; selected=("${releases[@]}") ;;
            2) label=site; selected=("${sites[@]}") ;;
            3) label=version; selected=("${versions[@]}") ;;
        esac
        for value in "${selected[@]}"; do
            [[ -n "$value" ]] || continue
            if [[ "$value" != "$current_tag" ]]; then
                number="$(bootstrap_number_from_tag "$value")" || {
                    print -u2 "bootstrap inventory has an invalid $label identity: $value"
                    return 1
                }
                [[ "$number" -lt "$current_number" ]] || {
                    print -u2 \
                        "bootstrap inventory cannot precede $current_tag with $value"
                    return 1
                }
                all_previous[$value]=1
            fi
            case "$label" in
                release) release_set[$value]=1 ;;
                site) site_set[$value]=1 ;;
                version) version_set[$value]=1 ;;
            esac
        done
    done

    for value in ${(k)all_previous}; do
        [[ -n "${release_set[$value]:-}" && -n "${site_set[$value]:-}" && \
           -n "${version_set[$value]:-}" ]] || {
            print -u2 \
                "previous bootstrap $value is not immutable on every publication surface"
            return 1
        }
    done
}

validate_bootstrap_release_records() {
    local current_tag="$1" records="$2"
    local tag draft prerelease immutable
    while IFS=$'\t' read -r tag draft prerelease immutable; do
        [[ -n "$tag" ]] || continue
        [[ "$prerelease" == true ]] || {
            print -u2 "bootstrap release is not marked as a prerelease: $tag"
            return 1
        }
        if [[ "$tag" == "$current_tag" && "$draft" == true && \
              "$immutable" == false ]]; then
            continue
        fi
        [[ "$draft" == false && "$immutable" == true ]] || {
            print -u2 "previous bootstrap release is not immutable: $tag"
            return 1
        }
    done <<< "$records"
}

assert_bootstrap_release_history() {
    local site="$1"
    local release_records release_tags site_tags version_tags
    release_records="$(gh api -H 'X-GitHub-Api-Version: 2026-03-10' --paginate \
        "repos/$REPOSITORY/releases?per_page=100" \
        --jq '.[] | [.tag_name, (.draft | tostring), (.prerelease | tostring), (.immutable | tostring)] | @tsv')"
    validate_bootstrap_release_records "$TAG" "$release_records"
    release_tags="$(print -r -- "$release_records" | /usr/bin/awk -F '\t' 'NF { print $1 }')"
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
