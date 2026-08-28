#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"

remote_tag_commit() {
    local repository="$1" remote="$2" tag="$3"
    /usr/bin/git -C "$repository" ls-remote --refs "$remote" "refs/tags/$tag" | \
        /usr/bin/awk 'NR == 1 { print $1 }'
}

verify_reserved_tag() {
    local repository="$1" remote="$2" tag="$3" commit="$4"
    require_git_commit_sha "$commit" || return
    local actual
    actual="$(remote_tag_commit "$repository" "$remote" "$tag")" || return
    [[ "$actual" == "$commit" ]] || {
        print -u2 \
            "release tag $tag must identify promotion $commit, got ${actual:-missing}"
        return 1
    }
}

reserve_tag() {
    local repository="$1" remote="$2" tag="$3" commit="$4"
    require_git_commit_sha "$commit" || return
    local actual
    actual="$(remote_tag_commit "$repository" "$remote" "$tag")" || return
    if [[ -n "$actual" ]]; then
        verify_reserved_tag "$repository" "$remote" "$tag" "$commit" || return
        print "Accepted existing release tag $tag at $commit"
        return
    fi

    local reservation="refs/oneview-release-reservations/current"
    /usr/bin/git -C "$repository" update-ref "$reservation" "$commit"
    if ! /usr/bin/git -C "$repository" push "$remote" \
        "${reservation}:refs/tags/$tag"; then
        /usr/bin/git -C "$repository" update-ref -d "$reservation"
        verify_reserved_tag "$repository" "$remote" "$tag" "$commit" || return
    else
        /usr/bin/git -C "$repository" update-ref -d "$reservation"
    fi
    verify_reserved_tag "$repository" "$remote" "$tag" "$commit" || return
    print "Reserved release tag $tag at $commit"
}

expect_failure() {
    local message="$1"
    shift
    if "$@" >/dev/null 2>&1; then
        print -u2 "release-tag self-test failed: $message"
        return 1
    fi
}

self_test() {
    local fixture remote repository first second
    fixture="$(/usr/bin/mktemp -d \
        "${TMPDIR:-/tmp}/oneview-release-tag.XXXXXX")"
    remote="$fixture/remote.git"
    repository="$fixture/repository"
    trap '/bin/rm -rf "$fixture"' EXIT
    /usr/bin/git init --bare --quiet "$remote"
    /usr/bin/git init --quiet "$repository"
    /usr/bin/git -C "$repository" config user.name OneView
    /usr/bin/git -C "$repository" config user.email oneview@example.invalid
    /usr/bin/git -C "$repository" remote add origin "$remote"
    print -rn first > "$repository/payload"
    /usr/bin/git -C "$repository" add payload
    /usr/bin/git -C "$repository" commit --quiet -m first
    first="$(/usr/bin/git -C "$repository" rev-parse HEAD)"
    /usr/bin/git -C "$repository" push --quiet origin HEAD:main
    reserve_tag "$repository" origin v0.9.0-bootstrap.1 "$first" \
        >/dev/null 2>&1
    verify_reserved_tag \
        "$repository" origin v0.9.0-bootstrap.1 "$first"
    reserve_tag "$repository" origin v0.9.0-bootstrap.1 "$first" \
        >/dev/null 2>&1

    print -rn second >> "$repository/payload"
    /usr/bin/git -C "$repository" commit --quiet -am second
    second="$(/usr/bin/git -C "$repository" rev-parse HEAD)"
    expect_failure "accepted an existing tag at a different commit" \
        reserve_tag "$repository" origin v0.9.0-bootstrap.1 "$second"
    verify_reserved_tag \
        "$repository" origin v0.9.0-bootstrap.1 "$first"
    expect_failure "accepted an abbreviated promotion SHA" \
        reserve_tag "$repository" origin v0.9.0-bootstrap.2 "${second[1,12]}"
    trap - EXIT
    /bin/rm -rf "$fixture"
    print "Release tag reservation self-test passed"
}

case "${1:-}" in
    reserve | verify)
        mode="$1"
        promotion_sha="${2:-}"
        require_git_commit_sha "$promotion_sha"
        validate_release_publication_contract
        [[ "$(/usr/bin/git -C "$ROOT" rev-parse --verify HEAD)" == \
           "$promotion_sha" ]] || {
            print -u2 "checkout does not match promotion SHA"
            exit 1
        }
        [[ -z "$(/usr/bin/git -C "$ROOT" status --porcelain)" ]] || {
            print -u2 "release source tree must be clean before tag reservation"
            exit 1
        }
        if [[ "$mode" == reserve ]]; then
            reserve_tag "$ROOT" origin "$(release_tag)" "$promotion_sha"
        else
            verify_reserved_tag "$ROOT" origin "$(release_tag)" "$promotion_sha"
        fi
        ;;
    --self-test)
        self_test
        ;;
    *)
        print -u2 "usage: reserve-release-tag.sh reserve|verify PROMOTION_SHA | --self-test"
        exit 2
        ;;
esac
