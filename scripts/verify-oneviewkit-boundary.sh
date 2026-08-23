#!/bin/zsh

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/release-common.sh"
ARTIFACT="$ROOT/Vendor/Sparkle/Artifact.json"
XCFRAMEWORK="$ROOT/Vendor/Sparkle.xcframework"
FRAMEWORK="$XCFRAMEWORK/macos-arm64_x86_64/Sparkle.framework"
FRAMEWORK_VERSION="$FRAMEWORK/Versions/B"
EXPECTED_VERSION="2.9.6"
EXPECTED_SOURCE_URL="https://github.com/sparkle-project/Sparkle/releases/download/2.9.6/Sparkle-for-Swift-Package-Manager.zip"
EXPECTED_SOURCE_SHA256="8d5fb41d960b43f4a68aa14126bf62b098544ec8d191cdcc73eb14e63a8e7606"
EXPECTED_LICENSE_SHA256="389a4e4e9a32f059775b13a06e25a591445ba229d2838d26dd3e7c0c45127cfe"

fail() {
    print -u2 "OneViewKit boundary verification failed: $1"
    exit 1
}

[[ -f "$ARTIFACT" ]] || fail "missing Sparkle artifact receipt"
[[ -d "$FRAMEWORK" ]] || fail "missing vendored Sparkle framework"
[[ "$(/usr/bin/shasum -a 256 "$ROOT/Vendor/Sparkle/LICENSE" | /usr/bin/awk '{print $1}')" == \
   "$EXPECTED_LICENSE_SHA256" ]] || fail "vendored Sparkle license differs from the pinned source"

/usr/bin/python3 - "$ARTIFACT" "$XCFRAMEWORK" "$EXPECTED_VERSION" \
    "$EXPECTED_SOURCE_URL" "$EXPECTED_SOURCE_SHA256" "$EXPECTED_LICENSE_SHA256" \
    "$(directory_tree_sha256 "$XCFRAMEWORK")" <<'PY'
import json
import plistlib
import sys
from pathlib import Path

receipt_path = Path(sys.argv[1])
xcframework = Path(sys.argv[2])
expected_version, expected_url, expected_source_hash, expected_license_hash, actual_tree_hash = sys.argv[3:]
receipt = json.loads(receipt_path.read_text(encoding="utf-8"))

expected_receipt = {
    "schemaVersion": 1,
    "version": expected_version,
    "sourceURL": expected_url,
    "sourceSHA256": expected_source_hash,
    "licenseSHA256": expected_license_hash,
    "slice": "macos-arm64_x86_64/Sparkle.framework",
}
for key, expected in expected_receipt.items():
    if receipt.get(key) != expected:
        raise SystemExit(f"Sparkle artifact receipt has unexpected {key}")

if receipt.get("xcframeworkTreeSHA256") != actual_tree_hash:
    raise SystemExit("vendored Sparkle tree differs from its checked-in receipt")

with (xcframework / "Info.plist").open("rb") as stream:
    xcframework_info = plistlib.load(stream)
libraries = xcframework_info.get("AvailableLibraries")
if not isinstance(libraries, list) or len(libraries) != 1:
    raise SystemExit("Sparkle XCFramework must contain exactly one macOS slice")
library = libraries[0]
if library.get("LibraryIdentifier") != "macos-arm64_x86_64":
    raise SystemExit("Sparkle XCFramework has an unexpected slice identifier")
if library.get("LibraryPath") != "Sparkle.framework":
    raise SystemExit("Sparkle XCFramework has an unexpected library path")
if library.get("SupportedPlatform") != "macos":
    raise SystemExit("Sparkle XCFramework has an unexpected platform")
if set(library.get("SupportedArchitectures", [])) != {"arm64", "x86_64"}:
    raise SystemExit("Sparkle XCFramework has unexpected architectures")

framework_info_path = xcframework / receipt["slice"] / "Versions/B/Resources/Info.plist"
with framework_info_path.open("rb") as stream:
    framework_info = plistlib.load(stream)
if framework_info.get("CFBundleIdentifier") != "org.sparkle-project.Sparkle":
    raise SystemExit("Sparkle framework has an unexpected bundle identifier")
if framework_info.get("CFBundleShortVersionString") != expected_version:
    raise SystemExit("Sparkle framework version differs from the pinned receipt")
PY

/usr/bin/codesign --verify --deep --strict "$FRAMEWORK"
signature=$(/usr/bin/codesign -dv --verbose=4 "$FRAMEWORK" 2>&1)
[[ "$signature" == *"Identifier=org.sparkle-project.Sparkle"* ]] \
    || fail "Sparkle code identity is unexpected"
[[ "$signature" == *"Signature=adhoc"* && "$signature" == *"runtime"* ]] \
    || fail "vendored Sparkle must retain its sealed ad-hoc hardened-runtime signature"

while IFS= read -r executable; do
    architectures=$(/usr/bin/lipo -archs "$executable")
    [[ " $architectures " == *" arm64 "* ]] \
        || fail "Sparkle executable lacks arm64: ${executable#$FRAMEWORK/}"
done < <(
    /usr/bin/find "$FRAMEWORK_VERSION" -type f -perm -111 -print0 \
        | while IFS= read -r -d '' candidate; do
            if /usr/bin/file "$candidate" | /usr/bin/grep -Fq "Mach-O"; then
                print -r -- "$candidate"
            fi
        done
)

work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneviewkit-boundary.XXXXXX")
trap '/bin/rm -rf "$work"' EXIT
/bin/mkdir -p \
    "$work/home" "$work/cache" "$work/config" "$work/security" "$work/clang" \
    "$work/Sources/BoundaryConsumer"

HOME="$work/home" \
XDG_CACHE_HOME="$work/cache" \
CLANG_MODULE_CACHE_PATH="$work/clang" \
SWIFTPM_MODULECACHE_OVERRIDE="$work/clang" \
    /usr/bin/swift package --disable-sandbox --package-path "$ROOT" \
    --cache-path "$work/cache" --config-path "$work/config" \
    --security-path "$work/security" dump-package \
    > "$work/package.json"

/usr/bin/python3 - "$work/package.json" <<'PY'
import json
import sys

package = json.load(open(sys.argv[1], encoding="utf-8"))
products = {product["name"]: product["targets"] for product in package["products"]}
targets = {target["name"]: target for target in package["targets"]}
if products.get("OneViewKit") != ["OneView"]:
    raise SystemExit("OneViewKit product must expose only the OneView target")
if targets.get("OneView", {}).get("dependencies") != []:
    raise SystemExit("OneView library target must not depend on Sparkle or the app")
application_dependencies = targets.get("OneViewApplication", {}).get("dependencies", [])
application_dependency_names = {
    dependency["byName"][0]
    for dependency in application_dependencies
    if "byName" in dependency
}
if application_dependency_names != {"OneView"}:
    raise SystemExit("OneViewApplication must depend only on the shared OneView target")
app_dependencies = targets.get("OneViewApp", {}).get("dependencies", [])
dependency_names = {
    dependency["byName"][0]
    for dependency in app_dependencies
    if "byName" in dependency
}
if dependency_names != {"OneViewApplication", "Sparkle"}:
    raise SystemExit("OneViewApp must compose the app-only target with Sparkle")
if targets.get("Sparkle", {}).get("type") != "binary":
    raise SystemExit("Sparkle must remain a binary target")
PY

/usr/bin/python3 - "$ROOT" "$work/Package.swift" <<'PY'
import json
import sys

root, destination = sys.argv[1:]
package_path = json.dumps(root)
source = f'''// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BoundaryConsumer",
    platforms: [.macOS(.v26)],
    dependencies: [.package(name: "OneView", path: {package_path})],
    targets: [
        .executableTarget(
            name: "BoundaryConsumer",
            dependencies: [.product(name: "OneViewKit", package: "OneView")]
        ),
    ]
)
'''
open(destination, "w", encoding="utf-8").write(source)
PY

cat > "$work/Sources/BoundaryConsumer/main.swift" <<'SWIFT'
import OneView

let mode: OneViewContentMode = .preview
print(mode.rawValue)
SWIFT

consumer_build_arguments=(
    build --disable-sandbox --package-path "$work"
    --cache-path "$work/cache" --config-path "$work/config"
    --security-path "$work/security" -c release -debug-info-format none
)
HOME="$work/home" \
XDG_CACHE_HOME="$work/cache" \
CLANG_MODULE_CACHE_PATH="$work/clang" \
SWIFTPM_MODULECACHE_OVERRIDE="$work/clang" \
    /usr/bin/swift "${consumer_build_arguments[@]}" -v \
    > "$work/build.log" 2>&1
consumer_bin_path="$(
    HOME="$work/home" \
    XDG_CACHE_HOME="$work/cache" \
    CLANG_MODULE_CACHE_PATH="$work/clang" \
    SWIFTPM_MODULECACHE_OVERRIDE="$work/clang" \
        /usr/bin/swift "${consumer_build_arguments[@]}" --show-bin-path
)"

consumer="$consumer_bin_path/BoundaryConsumer"
[[ -x "$consumer" ]] || fail "external OneViewKit consumer was not built"
[[ "$($consumer)" == "preview" ]] || fail "external OneViewKit consumer did not run"

if /usr/bin/otool -L "$consumer" | /usr/bin/grep -Fq "Sparkle.framework"; then
    fail "external OneViewKit consumer links Sparkle"
fi
if /usr/bin/find "$work/.build" \( \
    -name "Sparkle.framework" -o \
    -name "OneViewApplication.swiftmodule" -o \
    -path "*/OneViewApplication.build/*.o" \
\) -print -quit \
    | /usr/bin/grep -q .; then
    fail "external OneViewKit consumer compiled app-only code"
fi
if /usr/bin/grep -Eq -- '(-framework[[:space:]]+Sparkle|-lSparkle|Sparkle\.framework/Versions/[A-Za-z]+/Sparkle|-module-name[[:space:]]+OneViewApplication)' \
    "$work/build.log"; then
    fail "external OneViewKit consumer compiled or linked app-only code"
fi

print "OneViewKit application and Sparkle boundary verified"
