#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"

verify_checkout() {
    local repository="$1" mode="$2" expected="$3" remote="$4"
    require_git_commit_sha "$expected" || return
    [[ "$(/usr/bin/git -C "$repository" rev-parse --verify HEAD)" == \
       "$expected" ]] || {
        print -u2 "checkout HEAD does not match promotion SHA"
        return 1
    }
    [[ -z "$(/usr/bin/git -C "$repository" status --porcelain)" ]] || {
        print -u2 "promotion checkout is dirty"
        return 1
    }
    case "$mode" in
        exact)
            ;;
        main)
            [[ "${GITHUB_EVENT_NAME:-}" == workflow_dispatch && \
               "${GITHUB_REF:-}" == refs/heads/main ]] || {
                print -u2 "release promotion must be dispatched from refs/heads/main"
                return 1
            }
            /usr/bin/git -C "$repository" fetch --no-tags "$remote" \
                +refs/heads/main:refs/remotes/origin/main
            [[ "$(/usr/bin/git -C "$repository" rev-parse --verify origin/main)" == \
               "$expected" ]] || {
                print -u2 "promotion SHA is not the current origin/main"
                return 1
            }
            [[ -z "$(/usr/bin/git -C "$repository" status --porcelain)" ]] || {
                print -u2 "promotion checkout became dirty while reading origin/main"
                return 1
            }
            ;;
        *)
            print -u2 "promotion checkout mode must be exact or main"
            return 2
            ;;
    esac
}

expect_failure() {
    local message="$1"
    shift
    if "$@" >/dev/null 2>&1; then
        print -u2 "promotion-checkout self-test failed: $message"
        return 1
    fi
}

self_test() {
    local fixture remote repository first second
    fixture="$(/usr/bin/mktemp -d \
        "${TMPDIR:-/tmp}/oneview-promotion.XXXXXX")"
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
    GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/main \
        verify_checkout "$repository" main "$first" origin
    verify_checkout "$repository" exact "$first" origin
    GITHUB_EVENT_NAME=workflow_dispatch
    GITHUB_REF=refs/tags/v1.0.0
    expect_failure "accepted a tag dispatch" \
        verify_checkout "$repository" main "$first" origin
    GITHUB_REF=refs/heads/main
    print -rn dirty >> "$repository/payload"
    expect_failure "accepted a dirty checkout" \
        verify_checkout "$repository" exact "$first" origin
    /usr/bin/git -C "$repository" checkout --quiet -- payload
    print -rn second >> "$repository/payload"
    /usr/bin/git -C "$repository" commit --quiet -am second
    second="$(/usr/bin/git -C "$repository" rev-parse HEAD)"
    expect_failure "accepted an older promotion SHA" \
        verify_checkout "$repository" exact "$first" origin
    expect_failure "accepted an abbreviated promotion SHA" \
        verify_checkout "$repository" exact "${second[1,12]}" origin
    /usr/bin/git -C "$repository" push --quiet origin HEAD:main
    /usr/bin/git -C "$repository" checkout --quiet --detach "$first"
    GITHUB_EVENT_NAME=workflow_dispatch
    GITHUB_REF=refs/heads/main
    expect_failure "accepted a promotion after origin/main advanced" \
        verify_checkout "$repository" main "$first" origin
    trap - EXIT
    /bin/rm -rf "$fixture"
    print "Promotion checkout self-test passed"
}

case "${1:-}" in
    exact | main)
        verify_checkout "$ROOT" "$1" "${2:-}" origin
        ;;
    --self-test)
        self_test
        ;;
    *)
        print -u2 "usage: verify-promotion-checkout.sh exact|main PROMOTION_SHA | --self-test"
        exit 2
        ;;
esac
