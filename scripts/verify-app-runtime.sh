#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"
APP="${1:?path to OneView.app is required}"
EXPECTED="${APP:A}/Contents/MacOS/OneView"
PRODUCTION_HOME="${HOME:A}"
TEMPORARY_ROOT="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-runtime.XXXXXX")"
NETWORK_PROBE_PID=""
NETWORK_PROBE_URL=""

path_fingerprint() {
    local path="$1"
    if [[ -f "$path" ]]; then
        /usr/bin/shasum -a 256 "$path" | /usr/bin/awk '{print "file:" $1}'
    elif [[ -d "$path" ]]; then
        print -r -- "directory:$(directory_tree_sha256 "$path")"
    else
        print missing
    fi
}

preference_fingerprint() {
    local output
    output="$(/usr/bin/defaults export com.oneview.viewer - 2>/dev/null || print missing)"
    print -rn -- "$output" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print $1}'
}

recent_documents_fingerprint() {
    local output
    output="$(/usr/bin/defaults read com.oneview.viewer oneview.recent-documents 2>/dev/null || print missing)"
    print -rn -- "$output" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print $1}'
}

PREFERENCES_BEFORE="$(preference_fingerprint)"
RECENTS_BEFORE="$(recent_documents_fingerprint)"
SAVED_STATE_PATH="$PRODUCTION_HOME/Library/Saved Application State/com.oneview.viewer.savedState"
SAVED_STATE_BEFORE="$(path_fingerprint "$SAVED_STATE_PATH")"

matching_candidate_pids() {
    local candidate command
    for candidate in ${(@f)"$(/usr/bin/pgrep -x OneView || true)"}; do
        command="$(/bin/ps -p "$candidate" -o command= 2>/dev/null || true)"
        if [[ "$command" == "$EXPECTED" || "$command" == "$EXPECTED "* ]]; then
            print -r -- "$candidate"
        fi
    done
}

terminate_candidate() {
    local -a pids
    pids=(${(f)"$(matching_candidate_pids)"})
    (( ${#pids} == 0 )) || /bin/kill -TERM "${pids[@]}" 2>/dev/null || true
    for _ in {1..50}; do
        pids=(${(f)"$(matching_candidate_pids)"})
        (( ${#pids} == 0 )) && return 0
        /bin/sleep 0.1
    done
    /bin/kill -KILL "${pids[@]}" 2>/dev/null || true
}

stop_network_probe() {
    [[ -z "$NETWORK_PROBE_PID" ]] || {
        /bin/kill -TERM "$NETWORK_PROBE_PID" 2>/dev/null || true
        wait "$NETWORK_PROBE_PID" 2>/dev/null || true
        NETWORK_PROBE_PID=""
    }
}

start_network_probe() {
    local port_file="$TEMPORARY_ROOT/network-probe.port"
    local log_file="$TEMPORARY_ROOT/network-probe.log"
    /usr/bin/python3 "$ROOT/scripts/runtime-network-probe.py" \
        "$port_file" >"$log_file" 2>&1 &
    NETWORK_PROBE_PID="$!"
    for _ in {1..100}; do
        [[ ! -s "$port_file" ]] || break
        /bin/kill -0 "$NETWORK_PROBE_PID"
        /bin/sleep 0.02
    done
    [[ -s "$port_file" ]] || {
        print -u2 "runtime network probe did not start: $(<"$log_file")"
        return 1
    }
    local port="$(<"$port_file")"
    [[ "$port" == <-> && "$port" -gt 0 && "$port" -le 65535 ]] || {
        print -u2 "runtime network probe returned an invalid port: $port"
        return 1
    }
    NETWORK_PROBE_URL="http://127.0.0.1:$port/oneview-runtime-network-probe"
    [[ "$(/usr/bin/curl --fail --silent --show-error "$NETWORK_PROBE_URL")" \
        == oneview-network-probe ]] || {
        print -u2 "runtime network probe is not reachable"
        return 1
    }
}

cleanup() {
    terminate_candidate
    stop_network_probe
    /bin/rm -rf "$TEMPORARY_ROOT"
}
trap cleanup EXIT HUP INT TERM

verify_production_state() {
    [[ "$(preference_fingerprint)" == "$PREFERENCES_BEFORE" ]] || {
        print -u2 "runtime verification changed production OneView preferences"
        return 1
    }
    [[ "$(recent_documents_fingerprint)" == "$RECENTS_BEFORE" ]] || {
        print -u2 "runtime verification changed production recent documents"
        return 1
    }
    [[ "$(path_fingerprint "$SAVED_STATE_PATH")" == "$SAVED_STATE_BEFORE" ]] || {
        print -u2 "runtime verification changed production saved window state"
        return 1
    }
}

verify_isolated_launch() {
    local language="$1"
    local locale="$2"
    local temporary_home="$TEMPORARY_ROOT/Home-$language"
    local receipt="$TEMPORARY_ROOT/RuntimeReceipt-$language.json"
    local failure="$receipt.error"
    /bin/mkdir -p "$temporary_home/Library/Preferences" \
        "$temporary_home/Library/Application Support" \
        "$temporary_home/Library/Saved Application State"

    terminate_candidate
    /usr/bin/open -n -F -g \
        --env "HOME=$temporary_home" \
        --env "CFFIXED_USER_HOME=$temporary_home" \
        --env "ONEVIEW_RUNTIME_VERIFICATION=1" \
        --env "ONEVIEW_RUNTIME_VERIFICATION_OUTPUT=$receipt" \
        --env "ONEVIEW_RUNTIME_VERIFICATION_NETWORK_URL=$NETWORK_PROBE_URL" \
        "$APP" --args --verify-installed-runtime \
        -AppleLanguages "($language)" -AppleLocale "$locale"

    local pid=""
    local candidate actual
    for _ in {1..80}; do
        for candidate in ${(@f)"$(/usr/bin/pgrep -x OneView || true)"}; do
            actual="$(/bin/ps -p "$candidate" -o command= 2>/dev/null || true)"
            if [[ "$actual" == "$EXPECTED" || "$actual" == "$EXPECTED "* ]]; then
                pid="$candidate"
                break
            fi
        done
        [[ -z "$pid" ]] || break
        /bin/sleep 0.1
    done
    [[ -n "$pid" ]] || {
        print -u2 "the exact OneView app did not launch for AppleLanguages=$language: $EXPECTED"
        return 1
    }
    for _ in {1..300}; do
        [[ ! -f "$receipt" && ! -f "$failure" ]] || break
        /bin/kill -0 "$pid"
        /bin/sleep 0.1
    done
    if [[ -f "$failure" ]]; then
        print -u2 "runtime interface verification failed for $language: $(<"$failure")"
        return 1
    fi
    [[ -f "$receipt" ]] || {
        print -u2 "runtime interface receipt was not produced for $language"
        return 1
    }
    /bin/kill -0 "$pid"
    local environment
    environment="$(/bin/ps eww -p "$pid" -o command=)"
    print -r -- "$environment" | /usr/bin/grep -Fq "HOME=$temporary_home" || {
        print -u2 "runtime verification did not receive its temporary HOME for $language"
        return 1
    }
    print -r -- "$environment" | /usr/bin/grep -Fq "CFFIXED_USER_HOME=$temporary_home" || {
        print -u2 "runtime verification did not receive isolated preferences for $language"
        return 1
    }
    print -r -- "$environment" | /usr/bin/grep -Fq \
        "ONEVIEW_RUNTIME_VERIFICATION_OUTPUT=$receipt" || {
        print -u2 "runtime verification did not receive its exact receipt path for $language"
        return 1
    }
    print -r -- "$environment" | /usr/bin/grep -Fq \
        "ONEVIEW_RUNTIME_VERIFICATION=1" || {
        print -u2 "runtime verification did not receive its environment intent for $language"
        return 1
    }
    print -r -- "$environment" | /usr/bin/grep -Fq \
        "ONEVIEW_RUNTIME_VERIFICATION_NETWORK_URL=$NETWORK_PROBE_URL" || {
        print -u2 "runtime verification did not receive its loopback probe for $language"
        return 1
    }
    print -r -- "$actual" | /usr/bin/grep -Fq -- "--verify-installed-runtime" || {
        print -u2 "runtime verification did not receive its explicit launch intent for $language"
        return 1
    }
    print -r -- "$actual" | /usr/bin/grep -Fq -- "-AppleLanguages ($language)" || {
        print -u2 "runtime verification did not launch with AppleLanguages=$language"
        return 1
    }
    print -r -- "$actual" | /usr/bin/grep -Fq -- "-AppleLocale $locale" || {
        print -u2 "runtime verification did not launch with AppleLocale=$locale"
        return 1
    }
    /usr/bin/python3 "$ROOT/scripts/verify-runtime-interface-receipt.py" \
        "$receipt" "$ROOT/Sources/OneView/Resources/Localizable.xcstrings" "$language"
    terminate_candidate
    verify_production_state
    print "Runtime interface verified for AppleLanguages=$language in isolated state"
}

start_network_probe
verify_isolated_launch en en_US
verify_isolated_launch ru ru_RU

stop_network_probe
trap - EXIT HUP INT TERM
/bin/rm -rf "$TEMPORARY_ROOT"
print "Runtime launch verified in English and Russian isolated states: $APP"
