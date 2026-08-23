#!/bin/zsh

ONEVIEW_ROOT="${0:A:h:h}"
ONEVIEW_RELEASE_MANIFEST="${ONEVIEW_RELEASE_MANIFEST:-$ONEVIEW_ROOT/Resources/ReleaseManifest.json}"

manifest_value() {
    /usr/bin/plutil -extract "$1" raw -expect "$2" "$ONEVIEW_RELEASE_MANIFEST"
}

validate_release_manifest() {
    [[ -f "$ONEVIEW_RELEASE_MANIFEST" ]] || {
        print -u2 "ReleaseManifest not found: $ONEVIEW_RELEASE_MANIFEST"
        return 1
    }
    [[ "$(manifest_value schemaVersion integer)" == 1 ]] || {
        print -u2 "unsupported ReleaseManifest schema"
        return 1
    }
    local product bundle version build minimum architecture team sparkle feed repository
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
    [[ "$product" == OneView ]] || { print -u2 "unexpected productName: $product"; return 1; }
    [[ "$bundle" == com.oneview.viewer ]] || {
        print -u2 "unexpected bundleIdentifier: $bundle"
        return 1
    }
    [[ "$version" == <->.<->.<-> ]] || { print -u2 "invalid marketingVersion: $version"; return 1; }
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
