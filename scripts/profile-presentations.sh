#!/bin/zsh
set -euo pipefail
setopt NO_BG_NICE

ROOT="${0:A:h:h}"
APP="${ONEVIEW_PRESENTATION_PROFILE_APP:-$ROOT/Build/OneView.app}"
APP_EXECUTABLE="$APP/Contents/MacOS/OneView"
TRANSITIONS="${ONEVIEW_PRESENTATION_PROFILE_TRANSITIONS:-20}"
OUTPUT_ROOT="${ONEVIEW_PRESENTATION_PROFILE_OUTPUT_DIR:-$ROOT/Build/Profiles/presentation-$(date +%Y%m%d-%H%M%S)}"
CORPUS="$OUTPUT_ROOT/Corpus"
TRACE="$OUTPUT_ROOT/animation-hitches.trace"
POI_XML="$OUTPUT_ROOT/points-of-interest.xml"
HITCHES_XML="$OUTPUT_ROOT/hitches.xml"
HANGS_XML="$OUTPUT_ROOT/potential-hangs.xml"
BOUNDARY_RSS="$OUTPUT_ROOT/rss-exact-mount-boundaries.jsonl"
BOUNDARY_ACKS="$OUTPUT_ROOT/rss-boundary-uptimes.txt"
unset ONEVIEW_TRACE_RSS_ACKS
CONTINUOUS_RSS="$OUTPUT_ROOT/rss-continuous.jsonl"
PROCESS_BASELINE="$OUTPUT_ROOT/prelaunch-engine-pids.txt"
PROCESS_COHORT="$OUTPUT_ROOT/presentation-process-cohort.json"
FAMILY_ACKNOWLEDGEMENTS="$OUTPUT_ROOT/navigation-acknowledgements.txt"
MEASUREMENT_ACKNOWLEDGEMENTS="$OUTPUT_ROOT/measurement-acknowledgements.txt"
SVG_CPU_RECEIPT="$OUTPUT_ROOT/paused-svg-core-percent.json"
VIDEO_CPU_RECEIPT="$OUTPUT_ROOT/paused-video-core-percent.json"
RECEIPT="$OUTPUT_ROOT/receipt.json"
BUDGETS="$ROOT/Sources/OneView/Resources/ReleasePerformanceBudgets.json"
IDLE_SVG="$CORPUS/Idle/paused-animation.svg"
IDLE_VIDEO="$CORPUS/Idle/paused-video.mov"
TRACE_CLIENT="$OUTPUT_ROOT/oneview-presentation-trace-client"
PROCESS_SAMPLER="$OUTPUT_ROOT/oneview-process-sampler"
CONTINUOUS_SAMPLE_INTERVAL_MILLISECONDS=15
CONTINUOUS_SAMPLER_READY="$OUTPUT_ROOT/continuous-rss.ready"
CONTINUOUS_SAMPLER_START="$OUTPUT_ROOT/continuous-rss.start"
CONTINUOUS_SAMPLER_STOP="$OUTPUT_ROOT/continuous-rss.stop"
notify_pid=""
trace_pid=""
continuous_sampler_pid=""
pid=""
trace_channel=""

cleanup_trace_endpoints() {
    [[ -n "$trace_channel" ]] || return 0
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
    if [[ -n "$continuous_sampler_pid" ]]; then
        : > "$CONTINUOUS_SAMPLER_STOP"
        kill "$continuous_sampler_pid" >/dev/null 2>&1 || true
    fi
    [[ -n "$pid" ]] && kill -TERM "$pid" >/dev/null 2>&1 || true
    cleanup_trace_endpoints
}
trap cleanup_background_jobs EXIT HUP INT TERM

stop_oneview() {
    local target_pid="$pid"
    [[ -n "$target_pid" ]] || return 0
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
        "$ROOT/Sources/OneViewApplication/App/PresentationTraceWireProtocol.swift" \
        "$ROOT/Sources/OneViewApplication/App/PresentationTraceNamedPipe.swift" \
        "$ROOT/scripts/oneview-presentation-trace-client.swift" \
        -o "$TRACE_CLIENT"
    "$TRACE_CLIENT" --self-test > "$OUTPUT_ROOT/trace-client-self-test.txt"
    "$ROOT/scripts/build-idle-cpu-sampler.sh" "$PROCESS_SAMPLER"
    "$PROCESS_SAMPLER" --self-test > "$OUTPUT_ROOT/process-sampler-self-test.txt"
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
    print "Waiting for the exposed OneView window: $label (pid $pid)"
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

trace_control_command() {
    local command="$1"
    local timeout="${2:-10}"
    local receipt="${3:-$FAMILY_ACKNOWLEDGEMENTS}"
    "$TRACE_CLIENT" "$trace_channel" "$command" "$timeout" \
        >> "$receipt"
}

trace_navigation_command() {
    local command="$1"
    local target_ordinal="$2"
    local timeout="${3:-10}"
    local receipt="${4:-$FAMILY_ACKNOWLEDGEMENTS}"
    "$TRACE_CLIENT" \
        "$trace_channel" \
        "$command" \
        "$timeout" \
        "$target_ordinal" \
        >> "$receipt"
}

start_continuous_rss_sampler() {
    rm -f \
        "$CONTINUOUS_SAMPLER_READY" \
        "$CONTINUOUS_SAMPLER_START" \
        "$CONTINUOUS_SAMPLER_STOP"
    : > "$CONTINUOUS_RSS"
    : > "$BOUNDARY_ACKS"
    : > "$BOUNDARY_RSS"
    "$PROCESS_SAMPLER" \
        --continuous-rss \
        "$pid" \
        "$PROCESS_BASELINE" \
        "$PROCESS_COHORT" \
        "$CONTINUOUS_RSS" \
        "$CONTINUOUS_SAMPLE_INTERVAL_MILLISECONDS" \
        "$CONTINUOUS_SAMPLER_START" \
        "$CONTINUOUS_SAMPLER_STOP" \
        "$CONTINUOUS_SAMPLER_READY" \
        "$BOUNDARY_ACKS" \
        "$BOUNDARY_RSS" \
        "$(( TRANSITIONS + 1 ))" &
    continuous_sampler_pid=$!
    for _ in {1..200}; do
        [[ -s "$CONTINUOUS_SAMPLER_READY" ]] && return
        if ! kill -0 "$continuous_sampler_pid" >/dev/null 2>&1; then
            wait "$continuous_sampler_pid"
            exit 70
        fi
        sleep 0.01
    done
    print -u2 "Continuous RSS sampler did not initialize"
    exit 70
}

stop_continuous_rss_sampler() {
    [[ -n "$continuous_sampler_pid" ]] || return 0
    : > "$CONTINUOUS_SAMPLER_STOP"
    wait "$continuous_sampler_pid"
    continuous_sampler_pid=""
}

measure_paused_cpu() {
    local file="$1"
    local output="$2"
    local label="$3"
    local baseline_processes="$output.baseline-engine-pids.txt"
    stop_oneview
    "$PROCESS_SAMPLER" --write-baseline "$baseline_processes"
    launch_oneview "$label" "$file"
    trace_control_command pause 10 "$output.pause-acknowledgement.txt"
    sleep 5
    "$PROCESS_SAMPLER" \
        "$pid" \
        com.oneview.viewer \
        "$baseline_processes" \
        20 \
        250 \
        "$output"
    stop_oneview
}

[[ "$TRANSITIONS" == 20 ]] || {
    print -u2 "ONEVIEW_PRESENTATION_PROFILE_TRANSITIONS must be exactly 20"
    exit 64
}
[[ -d "$APP" ]] || { print -u2 "OneView.app not found: $APP"; exit 66; }
[[ -x "$APP_EXECUTABLE" ]] || { print -u2 "OneView executable not found: $APP_EXECUTABLE"; exit 66; }
command -v xcrun >/dev/null
command -v uuidgen >/dev/null

mkdir -p "$CORPUS"
build_trace_client
swift "$ROOT/scripts/generate-presentation-trace-corpus.swift" "$CORPUS"
/usr/bin/ditto \
    "$ROOT/Tests/OneViewTests/Fixtures/video-playback.mov" \
    "$CORPUS/04-video.mov"
/usr/bin/ditto \
    "$ROOT/Tests/OneViewTests/Fixtures/system-preview.rtf" \
    "$CORPUS/06-system-preview.rtf"
/usr/bin/ditto "$CORPUS/04-video.mov" "$IDLE_VIDEO"

"$PROCESS_SAMPLER" --write-baseline "$PROCESS_BASELINE"

launch_oneview transitions \
    "$CORPUS/01-raster.png" \
    "$CORPUS/02-pdf.pdf" \
    "$CORPUS/03-svg.svg" \
    "$CORPUS/04-video.mov" \
    "$CORPUS/05-text.md" \
    "$CORPUS/06-system-preview.rtf"

warmup_receipt="$OUTPUT_ROOT/warmup-navigation-acknowledgements.txt"
: > "$warmup_receipt"
position=0
direction=1
for _ in {1..2}; do
    for _ in {1..10}; do
        if (( position == 5 )); then direction=-1; fi
        if (( position == 0 )); then direction=1; fi
        if (( direction > 0 )); then command=next; else command=previous; fi
        target=$(( position + direction ))
        trace_navigation_command \
            "$command" \
            "$target" \
            10 \
            "$warmup_receipt"
        position=$target
        sleep 0.05
    done
done
"$PROCESS_SAMPLER" \
    --capture-cohort \
    "$pid" \
    "$PROCESS_BASELINE" \
    "$PROCESS_COHORT"
start_continuous_rss_sampler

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
# xctrace posts its start notification before the Points of Interest stream has
# always attached to the target on a loaded hosted runner. Let one settled run
# loop turn pass so the measurement begin receipt cannot fall through that gap.
sleep 1
export ONEVIEW_TRACE_RSS_ACKS="$BOUNDARY_ACKS"
: > "$FAMILY_ACKNOWLEDGEMENTS"
trace_control_command beginMeasurement 10 "$MEASUREMENT_ACKNOWLEDGEMENTS"
: > "$CONTINUOUS_SAMPLER_START"
# Keep the first navigation behind the baseline, without starting another
# sampler or repeatedly parsing the growing RSS log.
for _ in {1..200}; do
    [[ -s "$CONTINUOUS_RSS" ]] && break
    sleep 0.01
done
[[ -s "$CONTINUOUS_RSS" ]] || { print -u2 "Missing initial RSS sample"; exit 70; }
position=0
direction=1
for (( index = 1; index <= TRANSITIONS; index++ )); do
    if (( position == 5 )); then direction=-1; fi
    if (( position == 0 )); then direction=1; fi
    if (( direction > 0 )); then command=next; else command=previous; fi
    target=$(( position + direction ))
    trace_navigation_command "$command" "$target" 10
    position=$target
    sleep 0.1
done
unset ONEVIEW_TRACE_RSS_ACKS
sleep 1
trace_control_command endMeasurement 10 "$MEASUREMENT_ACKNOWLEDGEMENTS"
stop_continuous_rss_sampler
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
"$ROOT/scripts/run-presentation-trace-analyzer.sh" \
    "$POI_XML" \
    "$HITCHES_XML" \
    "$HANGS_XML" \
    "$BOUNDARY_RSS" \
    "$CONTINUOUS_RSS" \
    "$PROCESS_COHORT" \
    "$FAMILY_ACKNOWLEDGEMENTS" \
    "$SVG_CPU_RECEIPT" \
    "$VIDEO_CPU_RECEIPT" \
    "$BUDGETS" \
    "$CORPUS" \
    "$RECEIPT" \
    "$TRANSITIONS" \
    "$CONTINUOUS_SAMPLE_INTERVAL_MILLISECONDS" \
    "$commit" \
    "$instruments_version"

print "Trace: $TRACE"
