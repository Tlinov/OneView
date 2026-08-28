#!/bin/zsh

ONEVIEW_ROOT="${0:A:h:h}"
ONEVIEW_RELEASE_MANIFEST="${ONEVIEW_RELEASE_MANIFEST:-$ONEVIEW_ROOT/Resources/ReleaseManifest.json}"
readonly ONEVIEW_DISTRIBUTION_IDENTITY="Developer ID Application: FINLEY KIWM Q (M94V58FCVP)"

manifest_value() {
    /usr/bin/plutil -extract "$1" raw -expect "$2" "$ONEVIEW_RELEASE_MANIFEST"
}

manifest_optional_value() {
    /usr/bin/plutil -extract "$1" raw -expect "$2" "$ONEVIEW_RELEASE_MANIFEST" \
        2>/dev/null
}

release_tag() {
    manifest_value releaseTag string
}

release_role() {
    manifest_value releaseRole string
}

bootstrap_number_from_tag() {
    local tag="$1"
    local prefix="v0.9.0-bootstrap."
    local number="${tag#$prefix}"
    [[ "$tag" == "$prefix"* && "$number" == <-> && "$number" -gt 0 && \
       "$number" == "$(( 10#$number ))" ]] || {
        print -u2 "invalid bootstrap tag: $tag"
        return 1
    }
    print -r -- "$number"
}

release_notes_path() {
    print -r -- "$ONEVIEW_ROOT/Resources/ReleaseNotes/$(release_tag).md"
}

required_predecessor_value() {
    manifest_value "requiredPredecessor.$1" "$2"
}

is_sha256() {
    [[ ${#1} == 64 && "$1" != *[^0-9a-f]* ]]
}

require_git_commit_sha() {
    local commit="$1"
    [[ ${#commit} == 40 && "$commit" != *[^0-9a-f]* ]] || {
        print -u2 "promotion SHA must be a full lowercase Git commit SHA"
        return 1
    }
}

canonical_semantic_version() {
    local version="$1" part
    local -a parts
    parts=("${(@s:.:)version}")
    [[ ${#parts} == 3 ]] || return 1
    for part in "${parts[@]}"; do
        [[ "$part" == <-> && "$part" == "$(( 10#$part ))" ]] || return 1
    done
}

semantic_version_is_greater() {
    local candidate="$1" predecessor="$2" index
    local -a candidate_parts predecessor_parts
    canonical_semantic_version "$candidate" || return 1
    canonical_semantic_version "$predecessor" || return 1
    candidate_parts=("${(@s:.:)candidate}")
    predecessor_parts=("${(@s:.:)predecessor}")
    for index in {1..3}; do
        if (( 10#${candidate_parts[$index]} > 10#${predecessor_parts[$index]} )); then
            return 0
        fi
        if (( 10#${candidate_parts[$index]} < 10#${predecessor_parts[$index]} )); then
            return 1
        fi
    done
    return 1
}

validate_svg_security_contract() {
    local distribution javascript network navigation data_store background
    distribution="$(manifest_value svgSecurityContract.distributionBoundary string)"
    javascript="$(manifest_value svgSecurityContract.authoredJavaScriptPolicy string)"
    network="$(manifest_value svgSecurityContract.networkRequestPolicy string)"
    navigation="$(manifest_value svgSecurityContract.topLevelNavigationPolicy string)"
    data_store="$(manifest_value svgSecurityContract.websiteDataStore string)"
    background="$(manifest_value svgSecurityContract.webKitBackgroundCompatibility string)"

    [[ "$distribution" == developerIDWithoutAppSandbox ]] || {
        print -u2 "unsupported SVG distribution boundary: $distribution"
        return 1
    }
    [[ "$javascript" == enabled ]] || {
        print -u2 "unsupported authored SVG JavaScript policy: $javascript"
        return 1
    }
    [[ "$network" == blocked ]] || {
        print -u2 "unsupported SVG network policy: $network"
        return 1
    }
    [[ "$navigation" == isolatedDocumentOnly ]] || {
        print -u2 "unsupported SVG top-level navigation policy: $navigation"
        return 1
    }
    [[ "$data_store" == nonPersistent ]] || {
        print -u2 "unsupported SVG website data store: $data_store"
        return 1
    }
    [[ "$background" == drawsBackgroundKVC ]] || {
        print -u2 "unsupported WebKit background compatibility path: $background"
        return 1
    }

    local -a expected_triggers=(
        minimumSystemVersionChanged
        webKitSDKChanged
        appSandboxRequired
        authoredSVGJavaScriptPolicyChanged
        releaseTrustBoundaryChanged
    )
    local index=0 trigger actual
    for trigger in "${expected_triggers[@]}"; do
        actual="$(manifest_value "svgSecurityContract.reviewTriggers.$index" string)"
        [[ "$actual" == "$trigger" ]] || {
            print -u2 "unexpected SVG security review trigger at $index: $actual"
            return 1
        }
        index=$((index + 1))
    done
    if /usr/bin/plutil -extract "svgSecurityContract.reviewTriggers.$index" raw \
        "$ONEVIEW_RELEASE_MANIFEST" >/dev/null 2>&1; then
        print -u2 "SVG security review triggers contain an unowned value"
        return 1
    fi
    return 0
}

validate_release_manifest() {
    [[ -f "$ONEVIEW_RELEASE_MANIFEST" ]] || {
        print -u2 "ReleaseManifest not found: $ONEVIEW_RELEASE_MANIFEST"
        return 1
    }
    [[ "$(manifest_value schemaVersion integer)" == 2 ]] || {
        print -u2 "unsupported ReleaseManifest schema"
        return 1
    }
    local product bundle version build minimum architecture team sparkle feed repository notes
    local tag role predecessor_tag predecessor_role predecessor_version predecessor_build predecessor_sha
    product="$(manifest_value productName string)"
    bundle="$(manifest_value bundleIdentifier string)"
    version="$(manifest_value marketingVersion string)"
    build="$(manifest_value buildNumber integer)"
    minimum="$(manifest_value minimumSystemVersion string)"
    architecture="$(manifest_value architecture string)"
    team="$(manifest_value signingTeamIdentifier string)"
    sparkle="$(manifest_value sparkleVersion string)"
    feed="$(manifest_value sparkleFeedURL string)"
    repository="$(manifest_value releaseRepository string)"
    tag="$(release_tag)"
    role="$(release_role)"
    notes="$(release_notes_path)"
    [[ "$product" == OneView ]] || { print -u2 "unexpected productName: $product"; return 1; }
    [[ "$bundle" == com.oneview.viewer ]] || {
        print -u2 "unexpected bundleIdentifier: $bundle"
        return 1
    }
    canonical_semantic_version "$version" || {
        print -u2 "invalid marketingVersion: $version"
        return 1
    }
    [[ "$build" == <-> && "$build" -gt 0 ]] || { print -u2 "invalid buildNumber: $build"; return 1; }
    [[ "$minimum" == 26.0 ]] || {
        print -u2 "unsupported minimumSystemVersion: $minimum"
        return 1
    }
    [[ "$architecture" == arm64 ]] || { print -u2 "unsupported release architecture: $architecture"; return 1; }
    [[ "$team" == M94V58FCVP ]] || { print -u2 "unexpected signing team: $team"; return 1; }
    [[ "$sparkle" == 2.9.6 ]] || { print -u2 "unexpected Sparkle version: $sparkle"; return 1; }
    [[ "$feed" == https://amirtlinov.github.io/OneView-Releases/appcast.xml ]] || {
        print -u2 "unexpected Sparkle feed: $feed"
        return 1
    }
    [[ "$repository" == AmirTlinov/OneView-Releases ]] || {
        print -u2 "unexpected release repository: $repository"
        return 1
    }
    validate_svg_security_contract || return 1
    [[ -f "$notes" && -s "$notes" ]] || {
        print -u2 "release notes are missing for $tag: $notes"
        return 1
    }

    case "$role" in
        bootstrapPredecessor)
            local bootstrap_number
            bootstrap_number="$(bootstrap_number_from_tag "$tag")" || return 1
            [[ "$version" == 0.9.0 && "$build" == "$bootstrap_number" ]] || {
                print -u2 \
                    "bootstrap predecessor must use 0.9.0 and build N at v0.9.0-bootstrap.N"
                return 1
            }
            if /usr/bin/plutil -extract requiredPredecessor json -o - \
                "$ONEVIEW_RELEASE_MANIFEST" >/dev/null 2>&1; then
                print -u2 "bootstrap predecessor cannot require an earlier release"
                return 1
            fi
            ;;
        stable)
            [[ "$tag" == "v$version" ]] || {
                print -u2 "stable release tag must be v$version"
                return 1
            }
            predecessor_tag="$(required_predecessor_value tag string)" || {
                print -u2 "stable release is missing requiredPredecessor.tag"
                return 1
            }
            predecessor_role="$(required_predecessor_value releaseRole string)" || {
                print -u2 "stable release is missing requiredPredecessor.releaseRole"
                return 1
            }
            predecessor_version="$(required_predecessor_value marketingVersion string)" || {
                print -u2 "stable release is missing requiredPredecessor.marketingVersion"
                return 1
            }
            predecessor_build="$(required_predecessor_value buildNumber integer)" || {
                print -u2 "stable release is missing requiredPredecessor.buildNumber"
                return 1
            }
            [[ "$predecessor_tag" == v* && "$predecessor_tag" != "$tag" && \
               ( "$predecessor_role" == bootstrapPredecessor || \
                 "$predecessor_role" == stable ) && \
               "$predecessor_version" == <->.<->.<-> && \
               "$predecessor_build" == <-> && "$predecessor_build" -gt 0 && \
               "$predecessor_build" -lt "$build" ]] || {
                print -u2 "stable release has an invalid predecessor identity"
                return 1
            }
            semantic_version_is_greater "$version" "$predecessor_version" || {
                print -u2 "stable marketingVersion must advance past its predecessor"
                return 1
            }
            if [[ "$predecessor_role" == bootstrapPredecessor ]]; then
                local predecessor_bootstrap_number
                predecessor_bootstrap_number="$(bootstrap_number_from_tag \
                    "$predecessor_tag")" || {
                    print -u2 "stable release points to an invalid bootstrap predecessor"
                    return 1
                }
                [[ "$predecessor_version" == 0.9.0 && \
                   "$predecessor_build" == "$predecessor_bootstrap_number" ]] || {
                    print -u2 "stable release points to an invalid bootstrap predecessor"
                    return 1
                }
            fi
            predecessor_sha="$(manifest_optional_value \
                requiredPredecessor.archiveSHA256 string || true)"
            [[ -z "$predecessor_sha" ]] || is_sha256 "$predecessor_sha" || {
                print -u2 "requiredPredecessor.archiveSHA256 must be a lowercase SHA-256"
                return 1
            }
            ;;
        *)
            print -u2 "unsupported releaseRole: $role"
            return 1
            ;;
    esac
}

validate_release_publication_contract() {
    validate_release_manifest
    if [[ "$(release_role)" == stable ]]; then
        local predecessor_sha
        predecessor_sha="$(manifest_optional_value \
            requiredPredecessor.archiveSHA256 string || true)"
        is_sha256 "$predecessor_sha" || {
            print -u2 "stable publication requires requiredPredecessor.archiveSHA256"
            return 1
        }
    fi
}

validate_distribution_signature_output() {
    local signature="$1"
    local team_id
    team_id="$(manifest_value signingTeamIdentifier string)"
    if print -r -- "$signature" | /usr/bin/grep -Fq 'Signature=adhoc'; then
        print -u2 "distribution signature is ad-hoc"
        return 1
    fi
    print -r -- "$signature" | /usr/bin/grep -Fq \
        "Authority=$ONEVIEW_DISTRIBUTION_IDENTITY" || {
        print -u2 "distribution signature has the wrong Developer ID authority"
        return 1
    }
    print -r -- "$signature" | /usr/bin/grep -Fq "TeamIdentifier=$team_id" || {
        print -u2 "distribution signature has the wrong team identifier"
        return 1
    }
    print -r -- "$signature" | /usr/bin/grep -Eq 'flags=.*runtime' || {
        print -u2 "distribution signature is missing hardened runtime"
        return 1
    }
    print -r -- "$signature" | /usr/bin/grep -Fq 'Timestamp=' || {
        print -u2 "distribution signature is missing a trusted timestamp"
        return 1
    }
}

verify_distribution_signature() {
    local bundle="$1"
    /usr/bin/codesign --verify --deep --strict --verbose=2 "$bundle"
    local signature
    signature="$(/usr/bin/codesign -d --verbose=4 "$bundle" 2>&1)"
    validate_distribution_signature_output "$signature"
}

plist_set_string() {
    local plist="$1" key="$2" value="$3"
    /usr/libexec/PlistBuddy -c "Delete :$key" "$plist" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :$key string $value" "$plist"
}

plist_set_bool() {
    local plist="$1" key="$2" value="$3"
    /usr/libexec/PlistBuddy -c "Delete :$key" "$plist" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :$key bool $value" "$plist"
}

plist_set_integer() {
    local plist="$1" key="$2" value="$3"
    /usr/libexec/PlistBuddy -c "Delete :$key" "$plist" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :$key integer $value" "$plist"
}

directory_tree_sha256() {
    local directory="$1"
    /usr/bin/python3 - "$directory" <<'PY'
import hashlib
import os
import sys
from pathlib import Path

root = Path(sys.argv[1])
if not root.is_dir():
    raise SystemExit(f"directory tree does not exist: {root}")

digest = hashlib.sha256()
paths = sorted(root.rglob("*"), key=lambda item: item.relative_to(root).as_posix())
for path in paths:
    relative = path.relative_to(root).as_posix().encode()
    if path.is_symlink():
        digest.update(b"L\0" + relative + b"\0" + os.readlink(path).encode() + b"\0")
    elif path.is_file():
        digest.update(b"F\0" + relative + b"\0")
        with path.open("rb") as stream:
            while chunk := stream.read(1024 * 1024):
                digest.update(chunk)
        digest.update(b"\0")
    elif path.is_dir():
        digest.update(b"D\0" + relative + b"\0")
print(digest.hexdigest())
PY
}
