#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"
DRIVER_ROOT="$ROOT/scripts/sparkle-update-driver"
DRIVER_RECEIPT="$DRIVER_ROOT/SourceReceipt.json"

verify_driver_source() {
    [[ "$(/usr/bin/plutil -extract version raw "$DRIVER_RECEIPT")" == \
       "$(manifest_value sparkleVersion string)" ]] || {
        print -u2 "Sparkle integration driver version is not pinned to the release framework"
        return 2
    }
    [[ "$(/usr/bin/plutil -extract sourceCommit raw "$DRIVER_RECEIPT")" == \
       ac2def288cbff5cfc7df3ffef6abdf45b72bcb0a && \
       "$(/usr/bin/plutil -extract upstreamTreeObject raw "$DRIVER_RECEIPT")" == \
       1bd0a93a73aa517d12ef3056cc02eb4c1df3263a && \
       "$(/usr/bin/plutil -extract sourceURL raw "$DRIVER_RECEIPT")" == \
       https://github.com/sparkle-project/Sparkle/tree/ac2def288cbff5cfc7df3ffef6abdf45b72bcb0a/sparkle-cli ]] || {
        print -u2 "Sparkle integration driver has unexpected upstream provenance"
        return 2
    }
    [[ "$(/usr/bin/plutil -extract sourcesTreeSHA256 raw "$DRIVER_RECEIPT")" == \
       "$(directory_tree_sha256 "$DRIVER_ROOT/Sources")" ]] || {
        print -u2 "Sparkle integration driver source differs from its checked-in receipt"
        return 2
    }
}

compile_sparkle_driver() {
    local framework_parent="$1" fixture="$2" output="$3"
    local framework="$framework_parent/Sparkle.framework"
    local signature_output
    /bin/mkdir -p "$fixture/modules" "$fixture/include"
    /bin/ln -s "$framework/Versions/B/PrivateHeaders" "$fixture/include/Sparkle"
    /usr/bin/clang \
        -fobjc-arc -fmodules -fmodules-cache-path="$fixture/modules" \
        '-DSPU_OBJC_DIRECT=__attribute__((objc_direct))' \
        '-DSPU_OBJC_DIRECT_MEMBERS=__attribute__((objc_direct_members))' \
        -arch "$(manifest_value architecture string)" \
        "-mmacosx-version-min=$(manifest_value minimumSystemVersion string)" \
        -F "$framework_parent" -I "$fixture/include" \
        -framework Sparkle -framework Foundation -framework AppKit \
        "$DRIVER_ROOT"/Sources/*.m \
        -Wl,-rpath,@executable_path/OneView.app/Contents/Frameworks \
        -o "$output"
    if ! signature_output="$(/usr/bin/codesign --force --sign - --options runtime \
        "$output" 2>&1)"; then
        print -u2 "$signature_output"
        return 1
    fi
    [[ "$(/usr/bin/lipo -archs "$output")" == "$(manifest_value architecture string)" ]]
}

self_test_driver() {
    local fixture framework_parent driver
    fixture="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-sparkle-driver.XXXXXX")"
    trap '/bin/rm -rf "$fixture"' EXIT
    framework_parent="$ROOT/Vendor/Sparkle.xcframework/macos-arm64_x86_64"
    driver="$fixture/sparkle-update-driver"
    verify_driver_source
    compile_sparkle_driver "$framework_parent" "$fixture" "$driver"
    /usr/bin/otool -L "$driver" | /usr/bin/grep -Fq \
        '@rpath/Sparkle.framework/Versions/B/Sparkle'
    trap - EXIT
    /bin/rm -rf "$fixture"
    print "Pinned Sparkle programmatic driver self-test passed"
}

if [[ "${1:-}" == --self-test ]]; then
    self_test_driver
    exit
fi

PREFLIGHT_ONLY=0
if [[ "${1:-}" == --preflight ]]; then
    PREFLIGHT_ONLY=1
    shift
fi

PREDECESSOR="${1:?notarized predecessor OneView.app is required}"
CANDIDATE="${2:?notarized candidate OneView.app is required}"
PUBLIC_FEED="${3:?public HTTPS appcast URL is required}"

[[ "$PUBLIC_FEED" == https://* ]] || {
    print -u2 "Sparkle integration requires the public HTTPS appcast"
    exit 2
}
"$ROOT/scripts/verify-app.sh" --policy=notarized "$CANDIDATE"

PREDECESSOR_PLIST="$PREDECESSOR/Contents/Info.plist"
CANDIDATE_PLIST="$CANDIDATE/Contents/Info.plist"
PREDECESSOR_BUILD="$(/usr/bin/plutil -extract CFBundleVersion raw "$PREDECESSOR_PLIST")"
CANDIDATE_BUILD="$(/usr/bin/plutil -extract CFBundleVersion raw "$CANDIDATE_PLIST")"
[[ "$PREDECESSOR_BUILD" == <-> && "$CANDIDATE_BUILD" == <-> && \
   "$PREDECESSOR_BUILD" -lt "$CANDIDATE_BUILD" ]] || {
    print -u2 "Sparkle integration candidate is not newer than its predecessor"
    exit 2
}
[[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$PREDECESSOR_PLIST")" == \
   "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$CANDIDATE_PLIST")" ]] || {
    print -u2 "Sparkle integration bundles have different identities"
    exit 2
}
[[ "$(/usr/bin/plutil -extract SUFeedURL raw "$PREDECESSOR_PLIST")" == "$PUBLIC_FEED" ]] || {
    print -u2 "predecessor does not use the exact public appcast under test"
    exit 2
}
SPARKLE_PLIST="$PREDECESSOR/Contents/Frameworks/Sparkle.framework/Resources/Info.plist"
[[ "$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$SPARKLE_PLIST")" == \
   "$(manifest_value sparkleVersion string)" ]] || {
    print -u2 "predecessor does not contain pinned Sparkle $(manifest_value sparkleVersion string)"
    exit 2
}
[[ "$(/usr/bin/lipo -archs "$PREDECESSOR/Contents/MacOS/OneView")" == \
   "$(manifest_value architecture string)" ]] || {
    print -u2 "predecessor architecture differs from the release architecture"
    exit 2
}
/usr/bin/codesign --verify --deep --strict --verbose=2 "$PREDECESSOR"
PREDECESSOR_SIGNATURE="$(/usr/bin/codesign -d --verbose=4 "$PREDECESSOR" 2>&1)"
print -r -- "$PREDECESSOR_SIGNATURE" | /usr/bin/grep -Fq \
    "TeamIdentifier=$(manifest_value signingTeamIdentifier string)"
print -r -- "$PREDECESSOR_SIGNATURE" | /usr/bin/grep -Eq 'flags=.*runtime'
/usr/sbin/spctl --assess --type execute --verbose=2 "$PREDECESSOR"
/usr/bin/xcrun stapler validate "$PREDECESSOR"

FIXTURE="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-sparkle-update.XXXXXX")"
STAGED="$FIXTURE/OneView.app"
cleanup() {
    /bin/rm -rf "$FIXTURE"
}
trap cleanup EXIT
trap 'trap - EXIT HUP INT TERM; cleanup; exit 129' HUP
trap 'trap - EXIT HUP INT TERM; cleanup; exit 130' INT
trap 'trap - EXIT HUP INT TERM; cleanup; exit 143' TERM
/usr/bin/ditto "$PREDECESSOR" "$STAGED"
/bin/mkdir -p "$FIXTURE/home" "$FIXTURE/tmp" "$FIXTURE/modules" "$FIXTURE/include"

# Sparkle 2.9 removed the prebuilt CLI, but keeps its CLI source as the
# reference for unattended integrations. We compile that exact pinned source
# against the predecessor's embedded framework, then let SPUUpdater download,
# validate, extract and install the public update without Accessibility/TCC.
verify_driver_source
DRIVER="$FIXTURE/sparkle-update-driver"
compile_sparkle_driver "$STAGED/Contents/Frameworks" "$FIXTURE" "$DRIVER"
if [[ "$PREFLIGHT_ONLY" == 1 ]]; then
    print "Sparkle predecessor and programmatic driver preflight passed"
    exit 0
fi

if ! /usr/bin/python3 - "$FIXTURE" "$DRIVER" "$STAGED" "$PUBLIC_FEED" <<'PY'
import os
import signal
import subprocess
import sys

fixture, driver, staged, feed = sys.argv[1:]
environment = os.environ.copy()
environment.update({
    "HOME": os.path.join(fixture, "home"),
    "CFFIXED_USER_HOME": os.path.join(fixture, "home"),
    "TMPDIR": os.path.join(fixture, "tmp"),
})
command = [
    driver,
    staged,
    "--application", staged,
    "--check-immediately",
    "--feed-url", feed,
    "--user-agent-name", "OneView-release-gate",
    "--grant-automatic-checks",
    "--allow-major-upgrades",
    "--verbose",
]
with open(os.path.join(fixture, "update.stdout.log"), "wb") as stdout, \
     open(os.path.join(fixture, "update.stderr.log"), "wb") as stderr:
    process = subprocess.Popen(
        command,
        env=environment,
        stdout=stdout,
        stderr=stderr,
        start_new_session=True,
    )
    try:
        status = process.wait(timeout=600)
    except subprocess.TimeoutExpired:
        open(os.path.join(fixture, "driver-timeout"), "w").write("timeout\n")
        os.killpg(process.pid, signal.SIGTERM)
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
        status = 124
raise SystemExit(status)
PY
then
    [[ ! -f "$FIXTURE/driver-timeout" ]] || \
        print -u2 "the real Sparkle updater exceeded its 10 minute deadline"
    print -u2 "the real Sparkle updater rejected or failed the public update"
    /bin/cat "$FIXTURE/update.stderr.log" >&2
    exit 1
fi

INSTALLED_BUILD=""
for _ in {1..1200}; do
    INSTALLED_BUILD="$(/usr/bin/plutil -extract CFBundleVersion raw \
        "$STAGED/Contents/Info.plist" 2>/dev/null || true)"
    [[ "$INSTALLED_BUILD" == "$CANDIDATE_BUILD" ]] && break
    /bin/sleep 0.5
done
[[ "$INSTALLED_BUILD" == "$CANDIDATE_BUILD" ]] || {
    print -u2 "Sparkle completed without installing build $CANDIDATE_BUILD"
    /bin/cat "$FIXTURE/update.stderr.log" >&2
    exit 1
}

"$ROOT/scripts/verify-app.sh" --policy=notarized "$STAGED"
[[ "$(directory_tree_sha256 "$STAGED")" == "$(directory_tree_sha256 "$CANDIDATE")" ]] || {
    print -u2 "Sparkle installed content differs from the exact notarized candidate"
    exit 1
}
print "Real Sparkle $(manifest_value sparkleVersion string) update passed: $PREDECESSOR_BUILD -> $CANDIDATE_BUILD"
