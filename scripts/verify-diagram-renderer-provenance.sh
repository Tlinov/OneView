#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
PROVENANCE_PATHS=(
    scripts/diagram-renderer
    Sources/OneView/Resources/DocumentRenderer
)

verify_clean_rebuild() {
    local repository="$1"
    /usr/bin/git -C "$repository" diff --exit-code HEAD -- \
        "${PROVENANCE_PATHS[@]}" || return 1

    local untracked
    untracked="$(/usr/bin/git -C "$repository" ls-files --others --exclude-standard -- \
        "${PROVENANCE_PATHS[@]}")"
    [[ -z "$untracked" ]] || {
        print -u2 "renderer rebuild produced untracked artifacts:"
        print -u2 -r -- "$untracked"
        return 1
    }
}

self_test() {
    local fixture
    fixture="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-renderer-provenance.XXXXXX")"
    trap "/bin/rm -rf '$fixture'" EXIT
    /bin/mkdir -p \
        "$fixture/scripts/diagram-renderer" \
        "$fixture/Sources/OneView/Resources/DocumentRenderer"

    print -rn 'reviewed source' > "$fixture/scripts/diagram-renderer/source.js"
    print -rn 'generated-v1' > \
        "$fixture/Sources/OneView/Resources/DocumentRenderer/runtime.js"
    local baseline_hash
    baseline_hash="$(/usr/bin/shasum -a 256 \
        "$fixture/Sources/OneView/Resources/DocumentRenderer/runtime.js" | \
        /usr/bin/awk '{print $1}')"
    print -r -- "{\"runtimeSHA256\":\"$baseline_hash\"}" > \
        "$fixture/Sources/OneView/Resources/DocumentRenderer/metadata.json"

    /usr/bin/git -C "$fixture" init -q
    /usr/bin/git -C "$fixture" add .
    /usr/bin/git -C "$fixture" -c user.name=OneView -c user.email=oneview@example.invalid \
        commit -qm baseline
    verify_clean_rebuild "$fixture"

    print -rn 'generated-v2' > \
        "$fixture/Sources/OneView/Resources/DocumentRenderer/runtime.js"
    local replacement_hash
    replacement_hash="$(/usr/bin/shasum -a 256 \
        "$fixture/Sources/OneView/Resources/DocumentRenderer/runtime.js" | \
        /usr/bin/awk '{print $1}')"
    print -r -- "{\"runtimeSHA256\":\"$replacement_hash\"}" > \
        "$fixture/Sources/OneView/Resources/DocumentRenderer/metadata.json"
    if verify_clean_rebuild "$fixture" >/dev/null 2>&1; then
        print -u2 "renderer provenance accepted consistently replaced bytes and metadata"
        return 1
    fi

    /usr/bin/git -C "$fixture" reset --hard -q HEAD
    print -rn 'untracked runtime' > \
        "$fixture/Sources/OneView/Resources/DocumentRenderer/extra.js"
    if verify_clean_rebuild "$fixture" >/dev/null 2>&1; then
        print -u2 "renderer provenance accepted an untracked generated artifact"
        return 1
    fi
    print "Diagram renderer provenance self-test passed"
}

case "${1:-}" in
    --self-test)
        self_test
        ;;
    "")
        cd "$ROOT/scripts/diagram-renderer"
        npm ci
        npm run build
        npm run verify
        verify_clean_rebuild "$ROOT"
        print "Diagram renderer clean rebuild matches tracked runtime bytes"
        ;;
    *)
        print -u2 "usage: verify-diagram-renderer-provenance.sh [--self-test]"
        exit 2
        ;;
esac
