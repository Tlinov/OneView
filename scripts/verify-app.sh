#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
source "$ROOT/scripts/release-common.sh"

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
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")" == "$(manifest_value marketingVersion string)" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")" == "$(manifest_value buildNumber integer)" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")" == "$(manifest_value minimumSystemVersion string)" ]]
[[ "$(/usr/bin/plutil -extract marketingVersion raw "$RECEIPT")" == "$(manifest_value marketingVersion string)" ]]
[[ "$(/usr/bin/plutil -extract buildNumber raw "$RECEIPT")" == "$(manifest_value buildNumber integer)" ]]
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
[[ "$(/usr/bin/plutil -extract architectures.0 raw "$RECEIPT")" == "$(manifest_value architecture string)" ]]
[[ "$(/usr/bin/plutil -extract architectures raw "$RECEIPT")" == 1 ]]
[[ -n "$(/usr/bin/plutil -extract toolchain.swift raw "$RECEIPT")" ]]
[[ -n "$(/usr/bin/plutil -extract toolchain.xcode raw "$RECEIPT")" ]]
[[ -n "$(/usr/bin/plutil -extract toolchain.sdk raw "$RECEIPT")" ]]

[[ -x "$EXECUTABLE" ]] || { print -u2 "missing OneView executable"; exit 1; }
[[ -d "$SPARKLE" ]] || { print -u2 "missing embedded Sparkle.framework"; exit 1; }
for resource in \
    "$MODULE_RESOURCES/SupportedFormats.json" \
    "$MODULE_RESOURCES/ReleasePerformanceBudgets.json" \
    "$MODULE_RESOURCES/en.lproj/Localizable.strings" \
    "$MODULE_RESOURCES/ru.lproj/Localizable.strings" \
    "$APP/Contents/Resources/AppIcon.icns" \
    "$MODULE_RESOURCES/DocumentRenderer/Licenses" \
    "$MODULE_RESOURCES/Licenses/Sparkle.txt"; do
    [[ -e "$resource" ]] || { print -u2 "missing packaged resource: $resource"; exit 1; }
done
/usr/bin/cmp -s "$MODULE_RESOURCES/SupportedFormats.json" \
    "$ROOT/Sources/OneView/Resources/SupportedFormats.json"
/usr/bin/cmp -s "$MODULE_RESOURCES/ReleasePerformanceBudgets.json" \
    "$ROOT/Sources/OneView/Resources/ReleasePerformanceBudgets.json"
/usr/bin/cmp -s "$APP/Contents/Resources/AppIcon.icns" "$ROOT/Resources/AppIcon.icns"
/usr/bin/cmp -s "$MODULE_RESOURCES/Licenses/Sparkle.txt" "$ROOT/Vendor/Sparkle/LICENSE"
"$ROOT/scripts/verify-localizations.swift" \
    "$ROOT/Sources/OneView/Resources/Localizable.xcstrings" \
    "$MODULE_RESOURCES"
for duplicate in DocumentRenderer SupportedFormats.json ReleasePerformanceBudgets.json \
    en.lproj ru.lproj Licenses; do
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
[[ "$(/usr/bin/lipo -archs "$EXECUTABLE")" == "$(manifest_value architecture string)" ]] || {
    print -u2 "unexpected OneView architecture: $(/usr/bin/lipo -archs "$EXECUTABLE")"
    exit 1
}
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
    TEAM_ID="$(manifest_value signingTeamIdentifier string)"
    SIGNATURE="$(/usr/bin/codesign -d --verbose=4 "$APP" 2>&1)"
    print -r -- "$SIGNATURE" | /usr/bin/grep -Fq "Authority=Developer ID Application: FINLEY KIWM Q (M94V58FCVP)"
    print -r -- "$SIGNATURE" | /usr/bin/grep -Fq "TeamIdentifier=$TEAM_ID"
    print -r -- "$SIGNATURE" | /usr/bin/grep -Eq 'flags=.*runtime'
    print -r -- "$SIGNATURE" | /usr/bin/grep -Fq 'Timestamp='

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
        /usr/bin/codesign --verify --strict --verbose=2 "$component"
        COMPONENT_SIGNATURE="$(/usr/bin/codesign -d --verbose=4 "$component" 2>&1)"
        print -r -- "$COMPONENT_SIGNATURE" | /usr/bin/grep -Fq \
            "Authority=Developer ID Application: FINLEY KIWM Q (M94V58FCVP)"
        print -r -- "$COMPONENT_SIGNATURE" | /usr/bin/grep -Fq "TeamIdentifier=$TEAM_ID"
        print -r -- "$COMPONENT_SIGNATURE" | /usr/bin/grep -Eq 'flags=.*runtime'
        print -r -- "$COMPONENT_SIGNATURE" | /usr/bin/grep -Fq 'Timestamp='
    done

    ENTITLEMENTS="$(/usr/bin/codesign -d --entitlements :- "$APP" 2>/dev/null || true)"
    if print -r -- "$ENTITLEMENTS" | /usr/bin/grep -Fq '<key>'; then
        print -u2 "distribution app contains an unapproved hardened-runtime exception"
        exit 1
    fi
fi

if [[ "$POLICY" == notarized ]]; then
    /usr/bin/xcrun stapler validate "$APP"
fi

echo "Verified $POLICY app: $APP"
