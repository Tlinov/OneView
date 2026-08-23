#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
readonly SCRIPT_PATH="${0:A}"
source "$ROOT/scripts/release-common.sh"

validate_policy() {
    local policy="$1"
    validate_release_manifest
    case "$policy" in
        development)
            [[ -z "${ONEVIEW_CODESIGN_IDENTITY:-}" ]] || {
                print -u2 "development signing is always ad-hoc; remove ONEVIEW_CODESIGN_IDENTITY"
                return 2
            }
            [[ -z "${ONEVIEW_SPARKLE_PUBLIC_KEY:-}" ]] || {
                print -u2 "development signing does not accept a Sparkle public-key override"
                return 2
            }
            ;;
        distribution)
            : "${ONEVIEW_CODESIGN_IDENTITY:?distribution signing requires ONEVIEW_CODESIGN_IDENTITY}"
            : "${ONEVIEW_SPARKLE_PUBLIC_KEY:?distribution signing requires ONEVIEW_SPARKLE_PUBLIC_KEY}"
            [[ "$ONEVIEW_CODESIGN_IDENTITY" == "$ONEVIEW_DISTRIBUTION_IDENTITY" ]] || {
                print -u2 "distribution signing requires the exact OneView Developer ID identity"
                return 2
            }
            [[ "$ONEVIEW_SPARKLE_PUBLIC_KEY" =~ '^[A-Za-z0-9+/]+={0,2}$' && \
                ${#ONEVIEW_SPARKLE_PUBLIC_KEY} -ge 40 ]] || {
                print -u2 "ONEVIEW_SPARKLE_PUBLIC_KEY is not a base64 EdDSA public key"
                return 2
            }
            ;;
        *)
            print -u2 "signing policy must be development or distribution"
            return 2
            ;;
    esac
}

sparkle_components() {
    local framework="$1"
    local version="$framework/Versions/B"
    /usr/bin/printf '%s\n' \
        "$version/XPCServices/Downloader.xpc" \
        "$version/XPCServices/Installer.xpc" \
        "$version/Updater.app" \
        "$version/Autoupdate" \
        "$version/Sparkle" \
        "$framework"
}

validate_sparkle_layout() {
    local framework="$1"
    [[ -d "$framework" ]] || {
        print -u2 "embedded Sparkle.framework is missing"
        return 1
    }
    local component
    for component in ${(f)"$(sparkle_components "$framework")"}; do
        [[ -e "$component" ]] || {
            print -u2 "embedded Sparkle.framework is partial: ${component#$framework/}"
            return 1
        }
    done
    [[ -L "$framework/Versions/Current" && "$(/usr/bin/readlink "$framework/Versions/Current")" == B ]] || {
        print -u2 "embedded Sparkle.framework has an unexpected current version"
        return 1
    }
}

validate_distribution_bundle() {
    local app="$1"
    local plist="$app/Contents/Info.plist"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$plist")" == \
        "$(manifest_value sparkleFeedURL string)" ]] || {
        print -u2 "distribution bundle has the wrong Sparkle feed"
        return 1
    }
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$plist")" == \
        "$ONEVIEW_SPARKLE_PUBLIC_KEY" ]] || {
        print -u2 "distribution bundle has the wrong Sparkle public key"
        return 1
    }
}

sign_bundle() {
    local policy="$1"
    local app="$2"
    validate_policy "$policy"
    [[ -d "$app" ]] || { print -u2 "OneView.app not found: $app"; return 1; }
    local framework="$app/Contents/Frameworks/Sparkle.framework"
    validate_sparkle_layout "$framework"
    [[ -x "$app/Contents/MacOS/OneView" ]] || {
        print -u2 "OneView executable is missing"
        return 1
    }
    if [[ "$policy" == distribution ]]; then
        validate_distribution_bundle "$app"
    fi

    local identity="-"
    [[ "$policy" == development ]] || identity="$ONEVIEW_CODESIGN_IDENTITY"
    local sign_options=(--force --options runtime --sign "$identity")
    [[ "$identity" == - ]] || sign_options+=(--timestamp)
    local version="$framework/Versions/B"
    /usr/bin/codesign "${sign_options[@]}" \
        "$version/XPCServices/Installer.xpc"
    /usr/bin/codesign "${sign_options[@]}" --preserve-metadata=entitlements \
        "$version/XPCServices/Downloader.xpc"
    /usr/bin/codesign "${sign_options[@]}" "$version/Autoupdate"
    /usr/bin/codesign "${sign_options[@]}" "$version/Updater.app"
    /usr/bin/codesign "${sign_options[@]}" "$framework"
    local app_options=("${sign_options[@]}")
    if [[ "$policy" == development ]]; then
        app_options+=(--entitlements "$ROOT/Resources/Development.entitlements")
    fi
    /usr/bin/codesign "${app_options[@]}" "$app"

    if [[ "$policy" == distribution ]]; then
        verify_distribution_signature "$app"
    fi
}

expect_failure() {
    local message="$1"
    shift
    if "$@" >/dev/null 2>&1; then
        print -u2 "AppBundleSigner self-test failed: $message"
        return 1
    fi
}

self_test() {
    validate_release_manifest
    expect_failure "development accepted an identity override" \
        /usr/bin/env ONEVIEW_CODESIGN_IDENTITY=unexpected "$SCRIPT_PATH" preflight development
    expect_failure "development accepted a Sparkle-key override" \
        /usr/bin/env ONEVIEW_SPARKLE_PUBLIC_KEY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA= \
        "$SCRIPT_PATH" preflight development
    expect_failure "distribution accepted the wrong identity" \
        /usr/bin/env ONEVIEW_CODESIGN_IDENTITY=unexpected \
        ONEVIEW_SPARKLE_PUBLIC_KEY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA= \
        "$SCRIPT_PATH" preflight distribution
    local valid_signature ad_hoc_signature wrong_team_signature
    valid_signature="Authority=$ONEVIEW_DISTRIBUTION_IDENTITY
TeamIdentifier=$(manifest_value signingTeamIdentifier string)
flags=0x10000(runtime)
Timestamp=Aug 23, 2026 at 00:00:00"
    validate_distribution_signature_output "$valid_signature"
    ad_hoc_signature=$'Executable=/tmp/OneView\nSignature=adhoc\nTeamIdentifier=not set\nflags=0x10000(runtime)'
    expect_failure "distribution accepted an ad-hoc signature" \
        validate_distribution_signature_output "$ad_hoc_signature"
    wrong_team_signature="Authority=$ONEVIEW_DISTRIBUTION_IDENTITY
TeamIdentifier=WRONGTEAM1
flags=0x10000(runtime)
Timestamp=Aug 23, 2026 at 00:00:00"
    expect_failure "distribution accepted the wrong Team ID" \
        validate_distribution_signature_output "$wrong_team_signature"

    local directory framework version
    directory="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-signer.XXXXXX")"
    framework="$directory/OneView.app/Contents/Frameworks/Sparkle.framework"
    version="$framework/Versions/B"
    trap '/bin/rm -rf "$directory"' EXIT
    /bin/mkdir -p "$version/XPCServices/Downloader.xpc" "$version/XPCServices/Installer.xpc" \
        "$version/Updater.app"
    /usr/bin/touch "$version/Autoupdate" "$version/Sparkle"
    /bin/ln -s B "$framework/Versions/Current"
    validate_sparkle_layout "$framework"
    /bin/rm -rf "$version/XPCServices/Installer.xpc"
    expect_failure "partial Sparkle framework was accepted" validate_sparkle_layout "$framework"
    trap - EXIT
    /bin/rm -rf "$directory"
    print "AppBundleSigner self-test passed"
}

case "${1:-}" in
    preflight)
        validate_policy "${2:-}"
        ;;
    sign)
        sign_bundle "${2:-}" "${3:?path to OneView.app is required}"
        ;;
    --self-test)
        self_test
        ;;
    *)
        print -u2 "usage: app-bundle-signer.sh preflight POLICY | sign POLICY APP | --self-test"
        exit 2
        ;;
esac
