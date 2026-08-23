#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
APP="${ONEVIEW_PRESENTATION_PROFILE_APP:-/Applications/OneView.app}"
APP_EXECUTABLE="$APP/Contents/MacOS/OneView"
TRANSITIONS="${ONEVIEW_PRESENTATION_PROFILE_TRANSITIONS:-20}"
OUTPUT_ROOT="${ONEVIEW_PRESENTATION_PROFILE_OUTPUT_DIR:-$ROOT/Build/Profiles/presentation-$(date +%Y%m%d-%H%M%S)}"
CORPUS="$OUTPUT_ROOT/Corpus"
TRACE="$OUTPUT_ROOT/animation-hitches.trace"
POI_XML="$OUTPUT_ROOT/points-of-interest.xml"
HITCHES_XML="$OUTPUT_ROOT/hitches.xml"
HANGS_XML="$OUTPUT_ROOT/potential-hangs.xml"
RSS_TXT="$OUTPUT_ROOT/rss-bytes.txt"
SVG_CPU_RECEIPT="$OUTPUT_ROOT/paused-svg-core-percent.json"
VIDEO_CPU_RECEIPT="$OUTPUT_ROOT/paused-video-core-percent.json"
RECEIPT="$OUTPUT_ROOT/receipt.json"
BUDGETS="$ROOT/Sources/OneView/Resources/ReleasePerformanceBudgets.json"
IDLE_SVG="$CORPUS/Idle/paused-animation.svg"
IDLE_VIDEO="$CORPUS/Idle/paused-video.mov"
TRACE_CLIENT="$OUTPUT_ROOT/oneview-presentation-trace-client"
notify_pid=""
trace_pid=""
pid=""
trace_channel=""

cleanup_trace_endpoints() {
    [[ -n "$trace_channel" ]] || return
    local endpoint
    for endpoint in \
        "/tmp/oneview-presentation-trace-$trace_channel.commands" \
        "/tmp/oneview-presentation-trace-$trace_channel.acks"
    do
        [[ -p "$endpoint" && -O "$endpoint" ]] && rm -f "$endpoint"
    done
}

cleanup_background_jobs() {
    [[ -n "$notify_pid" ]] && kill "$notify_pid" >/dev/null 2>&1 || true
    [[ -n "$trace_pid" ]] && kill "$trace_pid" >/dev/null 2>&1 || true
    [[ -n "$pid" ]] && kill -TERM "$pid" >/dev/null 2>&1 || true
    cleanup_trace_endpoints
}
trap cleanup_background_jobs EXIT HUP INT TERM

stop_oneview() {
    local target_pid="$pid"
    [[ -n "$target_pid" ]] || return
    if kill -0 "$target_pid" >/dev/null 2>&1; then
        kill -TERM "$target_pid" >/dev/null 2>&1 || true
    fi
    for _ in {1..100}; do
        if ! kill -0 "$target_pid" >/dev/null 2>&1; then
            wait "$target_pid" >/dev/null 2>&1 || true
            cleanup_trace_endpoints
            pid=""
            trace_channel=""
            return
        fi
        sleep 0.1
    done
    print -u2 "OneView process $target_pid did not terminate within 10 seconds"
    exit 70
}

build_trace_client() {
    local tool_home="$OUTPUT_ROOT/TraceClientHome"
    local module_cache="$OUTPUT_ROOT/ModuleCache"
    mkdir -p "$tool_home" "$module_cache"
    HOME="$tool_home" \
    CLANG_MODULE_CACHE_PATH="$module_cache" \
    SWIFT_MODULE_CACHE_PATH="$module_cache" \
    swiftc \
        "$ROOT/Sources/OneView/App/PresentationTraceWireProtocol.swift" \
        "$ROOT/Sources/OneView/App/PresentationTraceNamedPipe.swift" \
        "$ROOT/scripts/oneview-presentation-trace-client.swift" \
        -o "$TRACE_CLIENT"
    "$TRACE_CLIENT" --self-test > "$OUTPUT_ROOT/trace-client-self-test.txt"
}

launch_oneview() {
    local label="$1"
    shift
    trace_channel="$(uuidgen | tr '[:upper:]' '[:lower:]')"
    local arguments=(
        --oneview-presentation-trace-channel "$trace_channel"
    )
    local file
    for file in "$@"; do
        arguments+=(--oneview-presentation-trace-file "$file")
    done
    "$APP_EXECUTABLE" "${arguments[@]}" \
        > "$OUTPUT_ROOT/$label.stdout.txt" \
        2> "$OUTPUT_ROOT/$label.stderr.txt" &
    pid=$!
    if ! "$TRACE_CLIENT" "$trace_channel" ready 20 \
        > "$OUTPUT_ROOT/$label.ready.txt" \
        2>> "$OUTPUT_ROOT/$label.stderr.txt"
    then
        if ! kill -0 "$pid" >/dev/null 2>&1; then
            wait "$pid" >/dev/null 2>&1 || true
            pid=""
        fi
        print -u2 "OneView did not mount the initial $label presentation"
        exit 70
    fi
}

trace_command() {
    local command="$1"
    local timeout="${2:-10}"
    "$TRACE_CLIENT" "$trace_channel" "$command" "$timeout" \
        >> "$OUTPUT_ROOT/navigation-acknowledgements.txt"
}

record_rss() {
    local rss_kilobytes
    rss_kilobytes="$(ps -o rss= -p "$pid" | tr -d ' ')"
    [[ -n "$rss_kilobytes" ]] || {
        print -u2 "OneView process $pid disappeared during profiling"
        exit 70
    }
    print $(( rss_kilobytes * 1024 )) >> "$RSS_TXT"
}

measure_paused_cpu() {
    local file="$1"
    local output="$2"
    local label="$3"
    local baseline_processes="$output.baseline-engine-pids.txt"
    stop_oneview
    ps -axo pid=,comm= | /usr/bin/awk '
        BEGIN { IGNORECASE = 1 }
        /WebKit|VTDecoder|VideoToolbox|MediaToolbox|CoreMedia/ { print $1 }
    ' > "$baseline_processes"
    launch_oneview "$label" "$file"
    trace_command pause 10
    sleep 5
    swift "$ROOT/scripts/sample-oneview-idle-cpu.swift" \
        "$pid" \
        com.oneview.viewer \
        "$baseline_processes" \
        20 \
        250 \
        "$output"
    stop_oneview
}

[[ "$TRANSITIONS" == <-> ]] && (( TRANSITIONS >= 20 )) || {
    print -u2 "ONEVIEW_PRESENTATION_PROFILE_TRANSITIONS must be at least 20"
    exit 64
}
[[ -d "$APP" ]] || { print -u2 "OneView.app not found: $APP"; exit 66; }
[[ -x "$APP_EXECUTABLE" ]] || { print -u2 "OneView executable not found: $APP_EXECUTABLE"; exit 66; }
command -v xcrun >/dev/null
command -v uuidgen >/dev/null

mkdir -p "$CORPUS"
build_trace_client
swift "$ROOT/scripts/generate-presentation-trace-corpus.swift" "$CORPUS"
/usr/bin/ditto "$ROOT/Tests/OneViewTests/Fixtures/video-playback.mov" "$IDLE_VIDEO"

launch_oneview transitions \
    "$CORPUS/wide.png" \
    "$CORPUS/tall.png" \
    "$CORPUS/square.png"

warm_commands=(next next previous previous)
for _ in {1..3}; do
    for command in "${warm_commands[@]}"; do
        trace_command "$command" 10
        sleep 0.05
    done
done

# The trace remains open long enough for every exact-frame acknowledgement and
# the final retargetable window morph to complete on a loaded release runner.
time_limit=$(( 10 + (TRANSITIONS + 1) / 2 ))
trace_notification="com.oneview.viewer.presentation-trace.$$.started"
notifyutil -1 "$trace_notification" > "$OUTPUT_ROOT/trace-started.txt" &
notify_pid=$!
xcrun xctrace record \
    --template 'Animation Hitches' \
    --instrument 'Points of Interest' \
    --attach "$pid" \
    --time-limit "${time_limit}s" \
    --output "$TRACE" \
    --notify-tracing-started "$trace_notification" \
    --no-prompt \
    > "$OUTPUT_ROOT/xctrace.stdout" \
    2> "$OUTPUT_ROOT/xctrace.stderr" &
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
: > "$RSS_TXT"
record_rss
commands=(next next previous previous)
for (( index = 1; index <= TRANSITIONS; index++ )); do
    command="${commands[$(( (index - 1) % ${#commands[@]} + 1 ))]}"
    trace_command "$command" 10
    record_rss
    sleep 0.1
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

measure_paused_cpu "$IDLE_SVG" "$SVG_CPU_RECEIPT" paused-svg
measure_paused_cpu "$IDLE_VIDEO" "$VIDEO_CPU_RECEIPT" paused-video

commit="$(git -C "$ROOT" rev-parse --verify HEAD 2>/dev/null || print unknown)"
instruments_version="$(xcrun xctrace version | head -1)"
swift "$ROOT/scripts/analyze-presentation-trace.swift" \
    "$POI_XML" \
    "$HITCHES_XML" \
    "$HANGS_XML" \
    "$RSS_TXT" \
    "$SVG_CPU_RECEIPT" \
    "$VIDEO_CPU_RECEIPT" \
    "$BUDGETS" \
    "$CORPUS" \
    "$RECEIPT" \
    "$TRANSITIONS" \
    "$commit" \
    "$instruments_version"

print "Trace: $TRACE"
