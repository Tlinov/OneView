#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"

compiled_resource_root() {
    local bundle="$1"
    if [[ -d "$bundle/Contents/Resources" ]]; then
        reply="$bundle/Contents/Resources"
    else
        reply="$bundle"
    fi
}

validate_compiled_localizations() {
    local compiled="$1"
    local source="$2"
    if [[ -f "$compiled/Localizable.xcstrings" ]]; then
        /usr/bin/cmp -s "$source/Localizable.xcstrings" \
            "$compiled/Localizable.xcstrings" || {
            print -u2 "compiled SwiftPM resource is stale: Localizable.xcstrings"
            return 1
        }
        return
    fi

    local language
    for language in en ru; do
        [[ -f "$compiled/$language.lproj/Localizable.strings" ]] || {
            print -u2 "compiled SwiftPM localization is missing: $language"
            return 1
        }
    done
    /usr/bin/python3 - \
        "$source/Localizable.xcstrings" \
        "$compiled/en.lproj/Localizable.strings" \
        "$compiled/ru.lproj/Localizable.strings" <<'PY'
import json
import subprocess
import sys

catalog_path, english_path, russian_path = sys.argv[1:]
with open(catalog_path, encoding="utf-8") as catalog_file:
    catalog = json.load(catalog_file)
for language, compiled_path in (("en", english_path), ("ru", russian_path)):
    expected = {
        key: entry["localizations"][language]["stringUnit"]["value"]
        for key, entry in catalog["strings"].items()
    }
    actual = json.loads(subprocess.check_output([
        "/usr/bin/plutil", "-convert", "json", "-o", "-", compiled_path,
    ]))
    if actual != expected:
        missing = sorted(set(expected) - set(actual))
        unexpected = sorted(set(actual) - set(expected))
        changed = sorted(
            key for key in set(expected) & set(actual)
            if expected[key] != actual[key]
        )
        print(
            f"compiled SwiftPM localization is stale: {language}; "
            f"missing={missing[:3]} unexpected={unexpected[:3]} changed={changed[:3]}",
            file=sys.stderr,
        )
        raise SystemExit(1)
PY
}

validate_compiled_resources() {
    local compiled_bundle="$1"
    local source="$2"
    local compiled
    compiled_resource_root "$compiled_bundle"
    compiled="$reply"
    local resource
    for resource in ReleasePerformanceBudgets.json SupportedFormats.json; do
        [[ -f "$compiled/$resource" ]] || {
            print -u2 "compiled SwiftPM resource is missing: $resource"
            return 1
        }
        /usr/bin/cmp -s "$source/$resource" "$compiled/$resource" || {
            print -u2 "compiled SwiftPM resource is stale: $resource"
            return 1
        }
    done
    validate_compiled_localizations "$compiled" "$source" || return
    [[ -d "$compiled/DocumentRenderer" ]] || {
        print -u2 "compiled SwiftPM resource is missing: DocumentRenderer"
        return 1
    }
    [[ "$(directory_tree_sha256 "$source/DocumentRenderer")" == \
        "$(directory_tree_sha256 "$compiled/DocumentRenderer")" ]] || {
        print -u2 "compiled SwiftPM resource is stale: DocumentRenderer"
        return 1
    }
}

swiftpm_build_arguments() {
    local configuration="$1"
    local architecture="$2"
    local policy="$3"
    reply=(build -c "$configuration" --arch "$architecture")
    guard_managed_development_sandbox "$policy"
    if [[ "${ONEVIEW_SWIFTPM_DISABLE_SANDBOX:-0}" == 1 ]]; then
        reply+=(--disable-sandbox -debug-info-format none)
    fi
}

guard_managed_development_sandbox() {
    local policy="$1"
    case "${ONEVIEW_SWIFTPM_DISABLE_SANDBOX:-0}" in
        0) ;;
        1)
            [[ "$policy" == development ]] || {
                print -u2 "SwiftPM sandbox bypass is available only for development packaging"
                return 2
            }
            ;;
        *)
            print -u2 "ONEVIEW_SWIFTPM_DISABLE_SANDBOX must be 0 or 1"
            return 2
            ;;
    esac
}

write_build_receipt() {
    local receipt="$1"
    local module_resources="$2"
    local executable="$3"
    local policy="$4"
    local temporary="${receipt}.plist"
    /usr/bin/plutil -create xml1 "$temporary"
    /usr/bin/plutil -insert schemaVersion -integer 2 "$temporary"
    /usr/bin/plutil -insert productName -string "$(manifest_value productName string)" "$temporary"
    /usr/bin/plutil -insert bundleIdentifier -string "$(manifest_value bundleIdentifier string)" "$temporary"
    /usr/bin/plutil -insert marketingVersion -string "$(manifest_value marketingVersion string)" "$temporary"
    /usr/bin/plutil -insert buildNumber -integer "$(manifest_value buildNumber integer)" "$temporary"
    /usr/bin/plutil -insert releaseTag -string "$(release_tag)" "$temporary"
    /usr/bin/plutil -insert releaseRole -string "$(release_role)" "$temporary"
    /usr/bin/plutil -insert minimumSystemVersion -string \
        "$(manifest_value minimumSystemVersion string)" "$temporary"
    /usr/bin/plutil -insert sparkleVersion -string "$(manifest_value sparkleVersion string)" "$temporary"
    /usr/bin/plutil -insert sparkleArtifact -dictionary "$temporary"
    /usr/bin/plutil -insert sparkleArtifact.sourceURL -string \
        "$(/usr/bin/plutil -extract sourceURL raw "$ROOT/Vendor/Sparkle/Artifact.json")" \
        "$temporary"
    /usr/bin/plutil -insert sparkleArtifact.sourceSHA256 -string \
        "$(/usr/bin/plutil -extract sourceSHA256 raw "$ROOT/Vendor/Sparkle/Artifact.json")" \
        "$temporary"
    /usr/bin/plutil -insert sparkleArtifact.licenseSHA256 -string \
        "$(/usr/bin/plutil -extract licenseSHA256 raw "$ROOT/Vendor/Sparkle/Artifact.json")" \
        "$temporary"
    /usr/bin/plutil -insert sparkleArtifact.xcframeworkTreeSHA256 -string \
        "$(/usr/bin/plutil -extract xcframeworkTreeSHA256 raw "$ROOT/Vendor/Sparkle/Artifact.json")" \
        "$temporary"
    /usr/bin/plutil -insert releaseManifestSHA256 -string \
        "$(/usr/bin/shasum -a 256 "$ONEVIEW_RELEASE_MANIFEST" | /usr/bin/awk '{print $1}')" \
        "$temporary"
    /usr/bin/plutil -insert sourceCommit -string \
        "$(git -C "$ROOT" rev-parse --verify HEAD 2>/dev/null || print unknown)" "$temporary"
    /usr/bin/plutil -insert sourceDirty -bool \
        "$([[ -z "$(git -C "$ROOT" status --porcelain)" ]] && print false || print true)" \
        "$temporary"
    /usr/bin/plutil -insert signingPolicy -string "$policy" "$temporary"
    /usr/bin/plutil -insert rendererSHA256 -string \
        "$(directory_tree_sha256 "$module_resources/DocumentRenderer")" "$temporary"
    /usr/bin/plutil -insert architectures -array "$temporary"
    local index=0
    local architecture
    for architecture in $(/usr/bin/lipo -archs "$executable"); do
        /usr/bin/plutil -insert "architectures.$index" -string "$architecture" "$temporary"
        (( index += 1 ))
    done
    /usr/bin/plutil -insert toolchain -dictionary "$temporary"
    /usr/bin/plutil -insert toolchain.swift -string \
        "$(/usr/bin/swift --version 2>&1 | /usr/bin/tr '\n' ' ')" "$temporary"
    /usr/bin/plutil -insert toolchain.xcode -string \
        "$(/usr/bin/xcodebuild -version 2>&1 | /usr/bin/tr '\n' ' ')" "$temporary"
    /usr/bin/plutil -insert toolchain.sdk -string \
        "$(/usr/bin/xcrun --sdk macosx --show-sdk-version)" "$temporary"
    /usr/bin/plutil -convert json -o "$receipt" "$temporary"
    /bin/rm -f "$temporary"
}

build_bundle() {
    local configuration="$1"
    local policy="$2"
    [[ "$configuration" == debug || "$configuration" == release ]] || {
        print -u2 "configuration must be debug or release"
        return 2
    }
    [[ "$policy" == development || "$policy" == distribution ]] || {
        print -u2 "bundle policy must be development or distribution"
        return 2
    }
    validate_release_manifest

    local architecture app staging contents macos resources frameworks bin_path package_resources
    local module_resources
    architecture="$(manifest_value architecture string)"
    app="$ROOT/Build/OneView.app"
    staging="$ROOT/Build/.OneView.building.$$"
    contents="$staging/Contents"
    macos="$contents/MacOS"
    resources="$contents/Resources"
    frameworks="$contents/Frameworks"
    module_resources="$resources/OneView_OneView.bundle"
    trap '/bin/rm -rf "$staging"' EXIT

    cd "$ROOT"
    local -a swiftpm_arguments
    swiftpm_build_arguments "$configuration" "$architecture" "$policy"
    swiftpm_arguments=("${reply[@]}")
    /usr/bin/swift "${swiftpm_arguments[@]}"
    /usr/bin/swift "$ROOT/scripts/generate-app-icon.swift"
    bin_path="$(/usr/bin/swift "${swiftpm_arguments[@]}" --show-bin-path)"
    package_resources="$bin_path/OneView_OneView.bundle"
    validate_compiled_resources "$package_resources" "$ROOT/Sources/OneView/Resources"
    local package_resource_root
    compiled_resource_root "$package_resources"
    package_resource_root="$reply"
    [[ -d "$bin_path/Sparkle.framework" ]] || {
        print -u2 "compiled Sparkle.framework is missing"
        return 1
    }

    /bin/rm -rf "$staging"
    /bin/mkdir -p "$macos" "$resources" "$frameworks" "$module_resources"
    /usr/bin/ditto "$bin_path/OneView" "$macos/OneView"
    /usr/bin/ditto "$package_resource_root/DocumentRenderer" \
        "$module_resources/DocumentRenderer"
    /usr/bin/ditto "$package_resource_root/ReleasePerformanceBudgets.json" \
        "$module_resources/ReleasePerformanceBudgets.json"
    /usr/bin/ditto "$package_resource_root/SupportedFormats.json" \
        "$module_resources/SupportedFormats.json"
    /usr/bin/xcrun xcstringstool compile \
        "$ROOT/Sources/OneView/Resources/Localizable.xcstrings" \
        --output-directory "$module_resources"
    /bin/mkdir -p "$module_resources/Licenses"
    /usr/bin/ditto "$ROOT/Vendor/Sparkle/LICENSE" \
        "$module_resources/Licenses/Sparkle.txt"
    /usr/bin/ditto "$bin_path/Sparkle.framework" "$frameworks/Sparkle.framework"
    /usr/bin/install_name_tool -delete_rpath @loader_path "$macos/OneView"
    /usr/bin/install_name_tool -add_rpath @executable_path/../Frameworks "$macos/OneView"
    /usr/bin/find "$module_resources/DocumentRenderer" -maxdepth 1 -type f \
        \( -name '*.metadata.json' -o -name '*.sha256' -o -name README.md \) -delete
    /usr/bin/swift "$ROOT/scripts/generate-info-plist.swift" \
        "$ROOT/Resources/Info.plist" \
        "$ROOT/Sources/OneView/Resources/SupportedFormats.json" \
        "$ROOT/Sources/OneView/Resources/Localizable.xcstrings" \
        "$contents/Info.plist" \
        "$resources"
    /usr/bin/ditto "$ROOT/Resources/AppIcon.icns" "$resources/AppIcon.icns"

    local plist="$contents/Info.plist"
    plist_set_string "$plist" CFBundleShortVersionString "$(manifest_value marketingVersion string)"
    plist_set_string "$plist" CFBundleVersion "$(manifest_value buildNumber integer)"
    plist_set_string "$plist" LSMinimumSystemVersion "$(manifest_value minimumSystemVersion string)"
    local key
    for key in SUFeedURL SUPublicEDKey SURequireSignedFeed SUVerifyUpdateBeforeExtraction \
        SUEnableAutomaticChecks SUAutomaticallyUpdate SUAllowsAutomaticUpdates \
        SUScheduledCheckInterval; do
        /usr/libexec/PlistBuddy -c "Delete :$key" "$plist" >/dev/null 2>&1 || true
    done
    if [[ "$policy" == distribution ]]; then
        : "${ONEVIEW_SPARKLE_PUBLIC_KEY:?distribution bundle requires ONEVIEW_SPARKLE_PUBLIC_KEY}"
        plist_set_string "$plist" SUFeedURL "$(manifest_value sparkleFeedURL string)"
        plist_set_string "$plist" SUPublicEDKey "$ONEVIEW_SPARKLE_PUBLIC_KEY"
        plist_set_bool "$plist" SURequireSignedFeed true
        plist_set_bool "$plist" SUVerifyUpdateBeforeExtraction true
        plist_set_bool "$plist" SUEnableAutomaticChecks true
        plist_set_bool "$plist" SUAutomaticallyUpdate false
        plist_set_bool "$plist" SUAllowsAutomaticUpdates false
        plist_set_integer "$plist" SUScheduledCheckInterval 86400
    fi

    write_build_receipt \
        "$resources/BuildReceipt.json" "$module_resources" "$macos/OneView" "$policy"
    /bin/rm -rf "$app"
    /bin/mv "$staging" "$app"
    trap - EXIT
    print -r -- "$app"
}

expect_failure() {
    local message="$1"
    shift
    if "$@" >/dev/null 2>&1; then
        print -u2 "AppBundleBuilder self-test failed: $message"
        return 1
    fi
}

validate_release_manifest_file() {
    local path="$1"
    ONEVIEW_RELEASE_MANIFEST="$path" validate_release_manifest
}

expect_manifest_string_rejection() {
    local source="$1" destination="$2" key="$3" value="$4" message="$5"
    /usr/bin/ditto "$source" "$destination"
    /usr/bin/plutil -replace "$key" -string "$value" "$destination"
    expect_failure "$message" validate_release_manifest_file "$destination"
}

self_test() {
    validate_release_manifest
    guard_managed_development_sandbox development
    ONEVIEW_SWIFTPM_DISABLE_SANDBOX=1 \
        swiftpm_build_arguments release arm64 development
    [[ " ${reply[*]} " == *" --disable-sandbox "* && \
       " ${reply[*]} " == *" -debug-info-format none "* ]] || {
        print -u2 "AppBundleBuilder self-test failed: managed development flags are incomplete"
        return 1
    }
    if ONEVIEW_SWIFTPM_DISABLE_SANDBOX=1 \
        guard_managed_development_sandbox distribution >/dev/null 2>&1; then
        print -u2 "AppBundleBuilder self-test failed: distribution accepted SwiftPM sandbox bypass"
        return 1
    fi
    if ONEVIEW_SWIFTPM_DISABLE_SANDBOX=unexpected \
        guard_managed_development_sandbox development >/dev/null 2>&1; then
        print -u2 "AppBundleBuilder self-test failed: invalid SwiftPM sandbox policy was accepted"
        return 1
    fi
    local directory source compiled nested nested_resources wrong_manifest
    directory="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-builder.XXXXXX")"
    source="$directory/source"
    compiled="$directory/compiled"
    nested="$directory/nested.bundle"
    nested_resources="$nested/Contents/Resources"
    wrong_manifest="$directory/ReleaseManifest.json"
    trap '/bin/rm -rf "$directory"' EXIT
    /bin/mkdir -p "$source" "$compiled"
    local resource
    for resource in ReleasePerformanceBudgets.json SupportedFormats.json Localizable.xcstrings; do
        /usr/bin/ditto "$ROOT/Sources/OneView/Resources/$resource" "$source/$resource"
        /usr/bin/ditto "$source/$resource" "$compiled/$resource"
    done
    /usr/bin/ditto "$ROOT/Sources/OneView/Resources/DocumentRenderer" "$source/DocumentRenderer"
    /usr/bin/ditto "$source/DocumentRenderer" "$compiled/DocumentRenderer"
    validate_compiled_resources "$compiled" "$source"

    /bin/rm -f "$compiled/SupportedFormats.json"
    expect_failure "missing resource was accepted" validate_compiled_resources "$compiled" "$source"
    /usr/bin/ditto "$source/SupportedFormats.json" "$compiled/SupportedFormats.json"
    print 'stale' >> "$compiled/ReleasePerformanceBudgets.json"
    expect_failure "stale resource was accepted" validate_compiled_resources "$compiled" "$source"

    /bin/mkdir -p "$nested_resources"
    /usr/bin/ditto "$source/ReleasePerformanceBudgets.json" \
        "$nested_resources/ReleasePerformanceBudgets.json"
    /usr/bin/ditto "$source/SupportedFormats.json" \
        "$nested_resources/SupportedFormats.json"
    /usr/bin/ditto "$source/DocumentRenderer" "$nested_resources/DocumentRenderer"
    /usr/bin/xcrun xcstringstool compile "$source/Localizable.xcstrings" \
        --output-directory "$nested_resources"
    validate_compiled_resources "$nested" "$source"
    /usr/libexec/PlistBuddy -c 'Set :menu.file stale' \
        "$nested_resources/en.lproj/Localizable.strings"
    expect_failure "stale nested localization was accepted" \
        validate_compiled_resources "$nested" "$source"

    expect_manifest_string_rejection \
        "$ONEVIEW_RELEASE_MANIFEST" "$wrong_manifest" \
        bundleIdentifier com.oneview.wrong \
        "wrong release manifest was accepted"
    expect_manifest_string_rejection \
        "$ONEVIEW_RELEASE_MANIFEST" "$wrong_manifest" \
        svgSecurityContract.distributionBoundary appSandbox \
        "another SVG distribution boundary was accepted"
    expect_manifest_string_rejection \
        "$ONEVIEW_RELEASE_MANIFEST" "$wrong_manifest" \
        svgSecurityContract.authoredJavaScriptPolicy disabled \
        "another authored SVG JavaScript policy was accepted"
    expect_manifest_string_rejection \
        "$ONEVIEW_RELEASE_MANIFEST" "$wrong_manifest" \
        svgSecurityContract.networkRequestPolicy allowed \
        "another SVG network policy was accepted"
    expect_manifest_string_rejection \
        "$ONEVIEW_RELEASE_MANIFEST" "$wrong_manifest" \
        svgSecurityContract.webKitBackgroundCompatibility publicAPI \
        "an unproved WebKit background path was accepted"
    expect_manifest_string_rejection \
        "$ONEVIEW_RELEASE_MANIFEST" "$wrong_manifest" \
        svgSecurityContract.reviewTriggers.4 unownedTrigger \
        "another SVG security review trigger was accepted"
    trap - EXIT
    /bin/rm -rf "$directory"
    print "AppBundleBuilder self-test passed"
}

case "${1:-}" in
    build)
        build_bundle "${2:-release}" "${3:-development}"
        ;;
    --self-test)
        self_test
        ;;
    *)
        print -u2 "usage: app-bundle-builder.sh build [debug|release] [development|distribution] | --self-test"
        exit 2
        ;;
esac
