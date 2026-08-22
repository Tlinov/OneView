#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
APP="${ONEVIEW_PRESENTATION_PROFILE_APP:-/Applications/OneView.app}"
TRANSITIONS="${ONEVIEW_PRESENTATION_PROFILE_TRANSITIONS:-20}"
OUTPUT_ROOT="${ONEVIEW_PRESENTATION_PROFILE_OUTPUT_DIR:-$ROOT/Build/Profiles/presentation-$(date +%Y%m%d-%H%M%S)}"
CORPUS="$OUTPUT_ROOT/Corpus"
TRACE="$OUTPUT_ROOT/animation-hitches.trace"
POI_XML="$OUTPUT_ROOT/points-of-interest.xml"
HITCHES_XML="$OUTPUT_ROOT/hitches.xml"
HANGS_XML="$OUTPUT_ROOT/potential-hangs.xml"
RSS_TXT="$OUTPUT_ROOT/rss-bytes.txt"
RECEIPT="$OUTPUT_ROOT/receipt.json"
notify_pid=""
trace_pid=""

cleanup_background_jobs() {
    [[ -n "$notify_pid" ]] && kill "$notify_pid" >/dev/null 2>&1 || true
    [[ -n "$trace_pid" ]] && kill "$trace_pid" >/dev/null 2>&1 || true
}
trap cleanup_background_jobs EXIT HUP INT TERM

[[ "$TRANSITIONS" == <-> ]] && (( TRANSITIONS >= 20 )) || {
    print -u2 "ONEVIEW_PRESENTATION_PROFILE_TRANSITIONS must be at least 20"
    exit 64
}
[[ -d "$APP" ]] || { print -u2 "OneView.app not found: $APP"; exit 66; }
command -v xcrun >/dev/null

mkdir -p "$CORPUS"
swift "$ROOT/scripts/generate-presentation-trace-corpus.swift" "$CORPUS"

/usr/bin/osascript -e 'tell application id "com.oneview.viewer" to quit' >/dev/null 2>&1 || true
for _ in {1..50}; do
    pgrep -x OneView >/dev/null || break
    sleep 0.1
done
open -a "$APP" "$CORPUS/wide.png" "$CORPUS/tall.png" "$CORPUS/square.png"
pid=""
for _ in {1..80}; do
    pid="$(pgrep -x OneView | head -1)"
    [[ -n "$pid" ]] && break
    sleep 0.1
done
[[ -n "$pid" ]] || { print -u2 "OneView did not launch"; exit 70; }

sleep 1
/usr/bin/osascript -e 'tell application id "com.oneview.viewer" to activate'
warm_key_codes=(124 124 123 123)
for _ in {1..3}; do
    for key_code in "${warm_key_codes[@]}"; do
        /usr/bin/osascript -e "tell application \"System Events\" to key code $key_code"
        sleep 0.65
    done
done
sleep 1

time_limit=$(( 5 + (TRANSITIONS * 2 + 4) / 5 ))
trace_notification="com.oneview.viewer.presentation-trace.$$.started"
notifyutil -1 "$trace_notification" >"$OUTPUT_ROOT/trace-started.txt" &
notify_pid=$!
xcrun xctrace record \
    --template 'Animation Hitches' \
    --instrument 'Points of Interest' \
    --attach "$pid" \
    --time-limit "${time_limit}s" \
    --output "$TRACE" \
    --notify-tracing-started "$trace_notification" \
    --no-prompt \
    >"$OUTPUT_ROOT/xctrace.stdout" \
    2>"$OUTPUT_ROOT/xctrace.stderr" &
trace_pid=$!

trace_ready=false
for _ in {1..100}; do
    if [[ -s "$OUTPUT_ROOT/trace-started.txt" ]]; then
        trace_ready=true
        break
    fi
    if ! kill -0 "$trace_pid" >/dev/null 2>&1; then
        wait "$trace_pid"
        exit 70
    fi
    sleep 0.1
done
[[ "$trace_ready" == true ]] || { print -u2 "Instruments did not start tracing"; exit 70; }
wait "$notify_pid"
notify_pid=""
rss_kilobytes="$(ps -o rss= -p "$pid" | tr -d ' ')"
print $(( rss_kilobytes * 1024 )) > "$RSS_TXT"
key_codes=(124 124 123 123)
for (( index = 1; index <= TRANSITIONS; index++ )); do
    key_code="${key_codes[$(( (index - 1) % ${#key_codes[@]} + 1 ))]}"
    /usr/bin/osascript -e "tell application \"System Events\" to key code $key_code"
    sleep 0.34
    rss_kilobytes="$(ps -o rss= -p "$pid" | tr -d ' ')"
    print $(( rss_kilobytes * 1024 )) >> "$RSS_TXT"
done
sleep 1
wait "$trace_pid"
trace_pid=""

xcrun xctrace export \
    --input "$TRACE" \
    --xpath "/trace-toc/run[@number='1']/data/table[@schema='os-signpost' and @category='PointsOfInterest']" \
    --output "$POI_XML" >/dev/null
xcrun xctrace export \
    --input "$TRACE" \
    --xpath "/trace-toc/run[@number='1']/data/table[@schema='hitches']" \
    --output "$HITCHES_XML" >/dev/null
xcrun xctrace export \
    --input "$TRACE" \
    --xpath "/trace-toc/run[@number='1']/data/table[@schema='potential-hangs']" \
    --output "$HANGS_XML" >/dev/null

commit="$(git -C "$ROOT" rev-parse --verify HEAD 2>/dev/null || print unknown)"
instruments_version="$(xcrun xctrace version | head -1)"
swift "$ROOT/scripts/analyze-presentation-trace.swift" \
    "$POI_XML" \
    "$HITCHES_XML" \
    "$HANGS_XML" \
    "$RSS_TXT" \
    "$RECEIPT" \
    "$TRANSITIONS" \
    "$commit" \
    "$instruments_version"

print "Trace: $TRACE"
