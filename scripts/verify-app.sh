#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"

verify_version_contract() {
    local plist="$1"
    local receipt="$2"
    local expected_marketing expected_build
    expected_marketing="$(manifest_value marketingVersion string)"
    expected_build="$(manifest_value buildNumber integer)"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" == \
        "$expected_marketing" ]] || {
        print -u2 "app has the wrong marketing version"
        return 1
    }
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")" == \
        "$expected_build" ]] || {
        print -u2 "app has the wrong build version"
        return 1
    }
    [[ "$(/usr/bin/plutil -extract marketingVersion raw "$receipt")" == \
        "$expected_marketing" ]] || {
        print -u2 "BuildReceipt has the wrong marketing version"
        return 1
    }
    [[ "$(/usr/bin/plutil -extract buildNumber raw "$receipt")" == \
        "$expected_build" ]] || {
        print -u2 "BuildReceipt has the wrong build version"
        return 1
    }
}

verify_architecture_contract() {
    local executable="$1"
    local receipt="$2"
    local expected actual
    expected="$(manifest_value architecture string)"
    actual="$(/usr/bin/lipo -archs "$executable")" || {
        print -u2 "unable to inspect OneView architecture"
        return 1
    }
    [[ "$actual" == "$expected" ]] || {
        print -u2 "unexpected OneView architecture: $actual"
        return 1
    }
    [[ "$(/usr/bin/plutil -extract architectures raw "$receipt")" == 1 && \
        "$(/usr/bin/plutil -extract architectures.0 raw "$receipt")" == "$expected" ]] || {
        print -u2 "BuildReceipt has the wrong architecture"
        return 1
    }
}

verify_expected_source_identity() {
    local receipt="$1"
    local expected_commit="$2"
    [[ (${#expected_commit} == 40 || ${#expected_commit} == 64) && \
        "$expected_commit" != *[^0-9a-fA-F]* ]] || {
        print -u2 "expected source commit is invalid"
        return 1
    }
    [[ "$(/usr/bin/plutil -extract sourceCommit raw "$receipt")" == \
        "${expected_commit:l}" ]] || {
        print -u2 "BuildReceipt belongs to another source commit"
        return 1
    }
    [[ "$(/usr/bin/plutil -extract sourceDirty raw "$receipt")" == false ]] || {
        print -u2 "BuildReceipt was produced from a dirty source tree"
        /usr/bin/git -C "$ROOT" status --short >&2
        return 1
    }
}

verify_app_icon() {
    local actual="$1"
    local expected_directory
    expected_directory="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-app-icon.XXXXXX")"
    (
        trap '/bin/rm -rf "$expected_directory"' EXIT
        /usr/bin/swift "$ROOT/scripts/generate-app-icon.swift" \
            "$expected_directory/AppIcon.icns" >/dev/null
        /usr/bin/cmp -s "$actual" "$expected_directory/AppIcon.icns"
    ) || {
        print -u2 "packaged app icon does not match Resources/AppIcon.svg"
        return 1
    }
}

verify_stapled_ticket() {
    local app="$1"
    /usr/bin/xcrun stapler validate "$app" || {
        print -u2 "notarized app is missing a valid stapled ticket"
        return 1
    }
}

verify_bundle_metadata_localizations() {
    local plist="$1"
    local resources="$2"
    (
        set -e
        local expected
        expected="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-metadata.XXXXXX")"
        trap '/bin/rm -rf "$expected"' EXIT
        /usr/bin/swift "$ROOT/scripts/generate-info-plist.swift" \
            "$ROOT/Resources/Info.plist" \
            "$ROOT/Sources/OneView/Resources/SupportedFormats.json" \
            "$ROOT/Sources/OneView/Resources/Localizable.xcstrings" \
            "$expected/Info.plist" \
            "$expected/Resources" || return 1

        [[ "$(/usr/bin/plutil -extract CFBundleLocalizations raw "$plist")" == 2 ]] \
            || return 1
        [[ "$(/usr/bin/plutil -extract CFBundleLocalizations.0 raw "$plist")" == en ]] \
            || return 1
        [[ "$(/usr/bin/plutil -extract CFBundleLocalizations.1 raw "$plist")" == ru ]] \
            || return 1

        local language key value index count
        for language in en ru; do
            local strings="$resources/$language.lproj/InfoPlist.strings"
            [[ -f "$strings" ]] || return 1
            [[ "$(/usr/bin/find "$resources/$language.lproj" -mindepth 1 \
                -maxdepth 1 -type f | /usr/bin/wc -l | /usr/bin/tr -d ' ')" == 1 ]] \
                || return 1
            /usr/bin/plutil -lint "$strings" >/dev/null || return 1
            /usr/bin/cmp -s \
                "$expected/Resources/$language.lproj/InfoPlist.strings" \
                "$strings" || return 1

            count="$(/usr/bin/plutil -extract CFBundleDocumentTypes raw "$plist")"
            for (( index = 0; index < count; index += 1 )); do
                key="$(/usr/bin/plutil -extract \
                    "CFBundleDocumentTypes.$index.CFBundleTypeName" raw "$plist")"
                value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$strings")"
                [[ -n "$value" ]] || return 1
            done
            count="$(/usr/bin/plutil -extract UTExportedTypeDeclarations raw "$plist")"
            for (( index = 0; index < count; index += 1 )); do
                key="$(/usr/bin/plutil -extract \
                    "UTExportedTypeDeclarations.$index.UTTypeDescription" raw "$plist")"
                value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$strings")"
                [[ -n "$value" ]] || return 1
            done
        done
        return 0
    )
}

expect_failure() {
    local message="$1"
    shift
    if "$@" >/dev/null 2>&1; then
        print -u2 "AppBundleVerifier self-test failed: $message"
        return 1
    fi
}

self_test() {
    validate_release_manifest
    local directory plist receipt app executable architecture_source expected_executable
    local wrong_executable wrong_arch candidate metadata_plist metadata_resources
    directory="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-verifier.XXXXXX")"
    plist="$directory/Info.plist"
    receipt="$directory/BuildReceipt.plist"
    app="$directory/AdHoc.app"
    executable="$app/Contents/MacOS/OneView"
    architecture_source="$directory/architecture.c"
    expected_executable="$directory/ExpectedArchitecture"
    wrong_executable="$directory/WrongArchitecture"
    metadata_plist="$directory/Metadata.plist"
    metadata_resources="$directory/MetadataResources"
    trap '/bin/rm -rf "$directory"' EXIT

    /usr/bin/plutil -create xml1 "$plist"
    /usr/bin/plutil -insert CFBundleShortVersionString -string \
        "$(manifest_value marketingVersion string)" "$plist"
    /usr/bin/plutil -insert CFBundleVersion -string \
        "$(manifest_value buildNumber integer)" "$plist"
    /usr/bin/plutil -create xml1 "$receipt"
    /usr/bin/plutil -insert marketingVersion -string \
        "$(manifest_value marketingVersion string)" "$receipt"
    /usr/bin/plutil -insert buildNumber -integer \
        "$(manifest_value buildNumber integer)" "$receipt"
    /usr/bin/plutil -insert architectures -array "$receipt"
    /usr/bin/plutil -insert architectures.0 -string \
        "$(manifest_value architecture string)" "$receipt"
    /usr/bin/plutil -insert sourceCommit -string \
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$receipt"
    /usr/bin/plutil -insert sourceDirty -bool false "$receipt"
    verify_version_contract "$plist" "$receipt"
    verify_expected_source_identity \
        "$receipt" AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA

    /usr/bin/plutil -replace sourceDirty -bool true "$receipt"
    expect_failure "dirty source receipt was accepted" \
        verify_expected_source_identity \
        "$receipt" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    /usr/bin/plutil -replace sourceDirty -bool false "$receipt"
    expect_failure "receipt from another source commit was accepted" \
        verify_expected_source_identity \
        "$receipt" bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

    /usr/bin/plutil -replace CFBundleShortVersionString -string 9.9.9 "$plist"
    expect_failure "wrong marketing version was accepted" \
        verify_version_contract "$plist" "$receipt"
    /usr/bin/plutil -replace CFBundleShortVersionString -string \
        "$(manifest_value marketingVersion string)" "$plist"
    /usr/bin/plutil -replace buildNumber -integer 999 "$receipt"
    expect_failure "wrong build version was accepted" \
        verify_version_contract "$plist" "$receipt"
    /usr/bin/plutil -replace buildNumber -integer \
        "$(manifest_value buildNumber integer)" "$receipt"

    print 'int main(void) { return 0; }' > "$architecture_source"
    /usr/bin/xcrun clang -arch "$(manifest_value architecture string)" \
        "$architecture_source" -o "$expected_executable"
    verify_architecture_contract "$expected_executable" "$receipt"
    /usr/bin/plutil -replace architectures.0 -string x86_64 "$receipt"
    expect_failure "wrong BuildReceipt architecture was accepted" \
        verify_architecture_contract "$expected_executable" "$receipt"
    /usr/bin/plutil -replace architectures.0 -string \
        "$(manifest_value architecture string)" "$receipt"

    wrong_arch=""
    for candidate in $(/usr/bin/lipo -archs /usr/bin/true); do
        if [[ "$candidate" != "$(manifest_value architecture string)" ]]; then
            wrong_arch="$candidate"
            break
        fi
    done
    [[ -n "$wrong_arch" ]] || {
        print -u2 "AppBundleVerifier self-test needs a non-release system architecture"
        return 1
    }
    /usr/bin/lipo /usr/bin/true -thin "$wrong_arch" -output "$wrong_executable"
    expect_failure "wrong executable architecture was accepted" \
        verify_architecture_contract "$wrong_executable" "$receipt"

    /bin/mkdir -p "$app/Contents/MacOS"
    /bin/cp /usr/bin/true "$executable"
    /bin/chmod +x "$executable"
    /usr/bin/plutil -create xml1 "$app/Contents/Info.plist"
    /usr/bin/plutil -insert CFBundleIdentifier -string com.oneview.verifier-self-test \
        "$app/Contents/Info.plist"
    /usr/bin/plutil -insert CFBundleExecutable -string OneView "$app/Contents/Info.plist"
    /usr/bin/plutil -insert CFBundlePackageType -string APPL "$app/Contents/Info.plist"
    /usr/bin/plutil -insert CFBundleVersion -string 1 "$app/Contents/Info.plist"
    /usr/bin/codesign --force --sign - "$app" >/dev/null 2>&1
    /usr/bin/codesign --verify --deep --strict "$app"
    expect_failure "distribution accepted an ad-hoc app" \
        verify_distribution_signature "$app"

    local valid_signature wrong_team_signature
    valid_signature="Authority=$ONEVIEW_DISTRIBUTION_IDENTITY
TeamIdentifier=$(manifest_value signingTeamIdentifier string)
flags=0x10000(runtime)
Timestamp=Aug 23, 2026 at 00:00:00"
    validate_distribution_signature_output "$valid_signature"
    wrong_team_signature="Authority=$ONEVIEW_DISTRIBUTION_IDENTITY
TeamIdentifier=WRONGTEAM1
flags=0x10000(runtime)
Timestamp=Aug 23, 2026 at 00:00:00"
    expect_failure "distribution accepted the wrong Team ID" \
        validate_distribution_signature_output "$wrong_team_signature"
    expect_failure "notarized policy accepted an app without a stapled ticket" \
        verify_stapled_ticket "$app"

    /usr/bin/swift "$ROOT/scripts/generate-info-plist.swift" \
        "$ROOT/Resources/Info.plist" \
        "$ROOT/Sources/OneView/Resources/SupportedFormats.json" \
        "$ROOT/Sources/OneView/Resources/Localizable.xcstrings" \
        "$metadata_plist" \
        "$metadata_resources"
    verify_bundle_metadata_localizations "$metadata_plist" "$metadata_resources"
    print 'stale' >> "$metadata_resources/ru.lproj/InfoPlist.strings"
    expect_failure "stale Russian Finder localization was accepted" \
        verify_bundle_metadata_localizations "$metadata_plist" "$metadata_resources"

    trap - EXIT
    /bin/rm -rf "$directory"
    print "AppBundleVerifier self-test passed"
}

if [[ "${1:-}" == --self-test ]]; then
    self_test
    exit 0
fi

POLICY="development"
if [[ "${1:-}" == --policy=* ]]; then
    POLICY="${1#--policy=}"
    shift
fi
APP="${1:?path to OneView.app is required}"
[[ "$POLICY" == development || "$POLICY" == distribution || "$POLICY" == notarized ]] || {
    print -u2 "unknown verification policy: $POLICY"
    exit 2
}

validate_release_manifest
[[ -d "$APP" ]] || { print -u2 "OneView.app not found: $APP"; exit 1; }

PLIST="$APP/Contents/Info.plist"
EXECUTABLE="$APP/Contents/MacOS/OneView"
RECEIPT="$APP/Contents/Resources/BuildReceipt.json"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
MODULE_RESOURCES="$APP/Contents/Resources/OneView_OneView.bundle"

/usr/bin/plutil -lint "$PLIST" >/dev/null
/usr/bin/plutil -p "$RECEIPT" >/dev/null
[[ "$(/usr/bin/plutil -extract schemaVersion raw "$RECEIPT")" == 2 ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")" == "$(manifest_value bundleIdentifier string)" ]]
verify_version_contract "$PLIST" "$RECEIPT"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")" == "$(manifest_value minimumSystemVersion string)" ]]
[[ "$(/usr/bin/plutil -extract releaseTag raw "$RECEIPT")" == "$(release_tag)" ]]
[[ "$(/usr/bin/plutil -extract releaseRole raw "$RECEIPT")" == "$(release_role)" ]]
[[ "$(/usr/bin/plutil -extract productName raw "$RECEIPT")" == "$(manifest_value productName string)" ]]
[[ "$(/usr/bin/plutil -extract bundleIdentifier raw "$RECEIPT")" == "$(manifest_value bundleIdentifier string)" ]]
[[ "$(/usr/bin/plutil -extract minimumSystemVersion raw "$RECEIPT")" == "$(manifest_value minimumSystemVersion string)" ]]
[[ "$(/usr/bin/plutil -extract sparkleVersion raw "$RECEIPT")" == "$(manifest_value sparkleVersion string)" ]]
[[ "$(/usr/bin/plutil -extract sparkleArtifact.sourceURL raw "$RECEIPT")" == \
    "$(/usr/bin/plutil -extract sourceURL raw "$ROOT/Vendor/Sparkle/Artifact.json")" ]]
[[ "$(/usr/bin/plutil -extract sparkleArtifact.sourceSHA256 raw "$RECEIPT")" == \
    "$(/usr/bin/plutil -extract sourceSHA256 raw "$ROOT/Vendor/Sparkle/Artifact.json")" ]]
[[ "$(/usr/bin/plutil -extract sparkleArtifact.licenseSHA256 raw "$RECEIPT")" == \
    "$(/usr/bin/plutil -extract licenseSHA256 raw "$ROOT/Vendor/Sparkle/Artifact.json")" ]]
[[ "$(/usr/bin/plutil -extract sparkleArtifact.xcframeworkTreeSHA256 raw "$RECEIPT")" == \
    "$(/usr/bin/plutil -extract xcframeworkTreeSHA256 raw "$ROOT/Vendor/Sparkle/Artifact.json")" ]]
[[ "$(/usr/bin/plutil -extract releaseManifestSHA256 raw "$RECEIPT")" == \
    "$(/usr/bin/shasum -a 256 "$ONEVIEW_RELEASE_MANIFEST" | /usr/bin/awk '{print $1}')" ]]
[[ "$(/usr/bin/plutil -extract rendererSHA256 raw "$RECEIPT")" == \
    "$(directory_tree_sha256 "$MODULE_RESOURCES/DocumentRenderer")" ]]
[[ -n "$(/usr/bin/plutil -extract toolchain.swift raw "$RECEIPT")" ]]
[[ -n "$(/usr/bin/plutil -extract toolchain.xcode raw "$RECEIPT")" ]]
[[ -n "$(/usr/bin/plutil -extract toolchain.sdk raw "$RECEIPT")" ]]
if [[ -n "${ONEVIEW_EXPECT_SOURCE_COMMIT:-}" ]]; then
    verify_expected_source_identity "$RECEIPT" "$ONEVIEW_EXPECT_SOURCE_COMMIT"
fi

[[ -x "$EXECUTABLE" ]] || { print -u2 "missing OneView executable"; exit 1; }
[[ -d "$SPARKLE" ]] || { print -u2 "missing embedded Sparkle.framework"; exit 1; }
for resource in \
    "$MODULE_RESOURCES/SupportedFormats.json" \
    "$MODULE_RESOURCES/ReleasePerformanceBudgets.json" \
    "$MODULE_RESOURCES/en.lproj/Localizable.strings" \
    "$MODULE_RESOURCES/ru.lproj/Localizable.strings" \
    "$APP/Contents/Resources/en.lproj/InfoPlist.strings" \
    "$APP/Contents/Resources/ru.lproj/InfoPlist.strings" \
    "$APP/Contents/Resources/AppIcon.icns" \
    "$MODULE_RESOURCES/DocumentRenderer/Licenses" \
    "$MODULE_RESOURCES/Licenses/Sparkle.txt"; do
    [[ -e "$resource" ]] || { print -u2 "missing packaged resource: $resource"; exit 1; }
done
/usr/bin/cmp -s "$MODULE_RESOURCES/SupportedFormats.json" \
    "$ROOT/Sources/OneView/Resources/SupportedFormats.json"
/usr/bin/cmp -s "$MODULE_RESOURCES/ReleasePerformanceBudgets.json" \
    "$ROOT/Sources/OneView/Resources/ReleasePerformanceBudgets.json"
verify_app_icon "$APP/Contents/Resources/AppIcon.icns"
/usr/bin/cmp -s "$MODULE_RESOURCES/Licenses/Sparkle.txt" "$ROOT/Vendor/Sparkle/LICENSE"
"$ROOT/scripts/verify-localizations.swift" \
    "$ROOT/Sources/OneView/Resources/Localizable.xcstrings" \
    "$MODULE_RESOURCES"
verify_bundle_metadata_localizations "$PLIST" "$APP/Contents/Resources"
for duplicate in DocumentRenderer SupportedFormats.json ReleasePerformanceBudgets.json \
    Licenses; do
    if [[ -e "$APP/Contents/Resources/$duplicate" ]]; then
        print -u2 "duplicated OneView resource owner: Contents/Resources/$duplicate"
        exit 1
    fi
done
if [[ -e "$APP/OneView_OneView.bundle" ]]; then
    print -u2 "OneView resource bundle is outside the sealed Contents directory"
    exit 1
fi
[[ "$(/usr/bin/plutil -extract CFBundleDocumentTypes raw "$PLIST")" == 5 ]]
[[ "$(/usr/bin/plutil -extract CFBundleDocumentTypes.4.LSHandlerRank raw "$PLIST")" == Alternate ]]
[[ "$(/usr/bin/plutil -extract CFBundleDocumentTypes.4.CFBundleTypeExtensions.0 raw "$PLIST")" == html ]]
if /usr/bin/plutil -extract CFBundleDocumentTypes.4.LSItemContentTypes raw "$PLIST" >/dev/null 2>&1; then
    print -u2 "packaged HTML declaration claims a broad content type"
    exit 1
fi
verify_architecture_contract "$EXECUTABLE" "$RECEIPT"
/usr/bin/otool -L "$EXECUTABLE" | /usr/bin/grep -Fq '@rpath/Sparkle.framework/Versions/B/Sparkle'
/usr/bin/otool -l "$EXECUTABLE" | /usr/bin/grep -Fq '@executable_path/../Frameworks'
[[ "$(/usr/bin/plutil -extract CFBundleShortVersionString raw \
    "$SPARKLE/Versions/B/Resources/Info.plist")" == "$(manifest_value sparkleVersion string)" ]]
/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP"

if [[ "$POLICY" == development ]]; then
    [[ "$(/usr/bin/plutil -extract signingPolicy raw "$RECEIPT")" == development ]]
    for key in SUFeedURL SUPublicEDKey SURequireSignedFeed SUVerifyUpdateBeforeExtraction \
        SUEnableAutomaticChecks SUAutomaticallyUpdate SUAllowsAutomaticUpdates \
        SUScheduledCheckInterval; do
        if /usr/bin/plutil -extract "$key" raw "$PLIST" >/dev/null 2>&1; then
            print -u2 "development app unexpectedly configures Sparkle key $key"
            exit 1
        fi
    done
else
    [[ "$(/usr/bin/plutil -extract signingPolicy raw "$RECEIPT")" == distribution ]]
    [[ "$(/usr/bin/plutil -extract sourceDirty raw "$RECEIPT")" == false ]]
    [[ "$(/usr/bin/plutil -extract sourceCommit raw "$RECEIPT")" != unknown ]]
    verify_distribution_signature "$APP"

    [[ "$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$PLIST")" == "$(manifest_value sparkleFeedURL string)" ]]
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :SURequireSignedFeed' "$PLIST")" == true ]]
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :SUVerifyUpdateBeforeExtraction' "$PLIST")" == true ]]
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :SUEnableAutomaticChecks' "$PLIST")" == true ]]
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :SUAutomaticallyUpdate' "$PLIST")" == false ]]
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :SUAllowsAutomaticUpdates' "$PLIST")" == false ]]
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :SUScheduledCheckInterval' "$PLIST")" == 86400 ]]
    PUBLIC_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$PLIST")"
    [[ "$PUBLIC_KEY" =~ '^[A-Za-z0-9+/]+={0,2}$' && ${#PUBLIC_KEY} -ge 40 ]] || {
        print -u2 "invalid Sparkle public key"
        exit 1
    }

    for component in \
        "$SPARKLE/Versions/B/XPCServices/Downloader.xpc" \
        "$SPARKLE/Versions/B/XPCServices/Installer.xpc" \
        "$SPARKLE/Versions/B/Updater.app" \
        "$SPARKLE/Versions/B/Autoupdate" \
        "$SPARKLE"; do
        [[ -e "$component" ]] || { print -u2 "missing signed component: $component"; exit 1; }
        verify_distribution_signature "$component"
    done

    ENTITLEMENTS="$(/usr/bin/codesign -d --entitlements :- "$APP" 2>/dev/null || true)"
    if print -r -- "$ENTITLEMENTS" | /usr/bin/grep -Fq '<key>'; then
        print -u2 "distribution app contains an unapproved hardened-runtime exception"
        exit 1
    fi
fi

if [[ "$POLICY" == notarized ]]; then
    verify_stapled_ticket "$APP"
fi

echo "Verified $POLICY app: $APP"
