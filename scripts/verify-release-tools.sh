#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"
source "$ROOT/scripts/release-common.sh"
export HOME="$ROOT/.build/release-tools/home"
export CFFIXED_USER_HOME="$HOME"
export CLANG_MODULE_CACHE_PATH="$ROOT/.build/release-tools/module-cache"
export SWIFT_MODULE_CACHE_PATH="$CLANG_MODULE_CACHE_PATH"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
/bin/mkdir -p "$HOME" "$CLANG_MODULE_CACHE_PATH"
validate_release_manifest
SPARKLE_VERSION="$(manifest_value sparkleVersion string)"
scripts/verify-oneviewkit-boundary.sh
TREE_FIXTURE="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/oneview-tree-hash.XXXXXX")"
trap '/bin/rm -rf "$TREE_FIXTURE"' EXIT
print -rn payload > "$TREE_FIXTURE/file"
TREE_BASELINE="$(directory_tree_sha256 "$TREE_FIXTURE")"
/bin/mkdir "$TREE_FIXTURE/empty"
[[ "$(directory_tree_sha256 "$TREE_FIXTURE")" != "$TREE_BASELINE" ]] || {
    print -u2 "directory tree receipt ignored an empty directory"
    exit 1
}
/bin/rmdir "$TREE_FIXTURE/empty"
/bin/ln -s file "$TREE_FIXTURE/link"
TREE_LINK="$(directory_tree_sha256 "$TREE_FIXTURE")"
/bin/rm "$TREE_FIXTURE/link"
/bin/ln -s missing "$TREE_FIXTURE/link"
[[ "$(directory_tree_sha256 "$TREE_FIXTURE")" != "$TREE_LINK" ]] || {
    print -u2 "directory tree receipt ignored a symlink target"
    exit 1
}
/bin/rm -rf "$TREE_FIXTURE"
trap - EXIT
/usr/bin/grep -Fq 'push:' .github/workflows/ci.yml
if /usr/bin/grep -Fq 'branches: [main]' .github/workflows/ci.yml; then
    print -u2 "source CI must run for pushes to every branch"
    exit 1
fi
/usr/bin/grep -Fq \
    "(github.event_name == 'push' && github.ref == 'refs/heads/main') ||" \
    .github/workflows/ci.yml
scripts/verify-release-workflow.py --self-test
scripts/verify-release-workflow.py
[[ "$(/usr/bin/grep -c 'validate_release_publication_contract' \
    .github/workflows/release.yml)" == 2 ]]
CONFIRMATION_KEY='ONEVIEW_CONFIRM'_PUBLISH
if /usr/bin/grep -Rq "$CONFIRMATION_KEY" .github scripts; then
    print -u2 "manual exact-SHA promotion owns approval; a second confirmation is not allowed"
    exit 1
fi
/usr/bin/grep -Fq \
    "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz" \
    .github/workflows/release.yml
/usr/bin/grep -Fq 'SWIFTFORMAT_VERSION="0.60.1"' scripts/install-source-check-tools.sh
/usr/bin/grep -Fq 'SWIFTLINT_VERSION="0.63.2"' scripts/install-source-check-tools.sh
/usr/bin/grep -Fq 'ACTIONLINT_VERSION="1.7.12"' scripts/install-source-check-tools.sh
/usr/bin/grep -Fq 'run: make diagram-renderer-reproducibility' .github/workflows/ci.yml
[[ "$(/usr/bin/grep -Fc 'ONEVIEW_EXPECT_SOURCE_COMMIT="$GITHUB_SHA" make' \
    .github/workflows/ci.yml)" == 2 ]]
[[ "$(/usr/bin/grep -Rh -c './scripts/install-source-check-tools.sh' \
    .github/workflows/ci.yml .github/workflows/release.yml | \
    /usr/bin/awk -F: '{ total += $NF } END { print total }')" == 3 ]]
zsh -n scripts/release-common.sh scripts/package-app.sh scripts/app-bundle-builder.sh \
    scripts/app-bundle-signer.sh scripts/verify-app.sh \
    scripts/install-app.sh scripts/notarize-app.sh scripts/release-app.sh scripts/publish-release.sh \
    scripts/verify-app-runtime.sh scripts/verify-build-host.sh scripts/install-source-check-tools.sh \
    scripts/verify-promotion-checkout.sh scripts/reserve-release-tag.sh \
    scripts/verify-oneviewkit-boundary.sh scripts/verify-sparkle-update-integration.sh \
    scripts/verify-diagram-renderer-provenance.sh scripts/verify-release-evidence-families.sh \
    scripts/generate-presentation-fidelity-fixtures.sh \
    scripts/run-presentation-fidelity-corpus.sh

DRAFT_LINE="$(/usr/bin/grep -n '^ensure_exact_github_release$' scripts/publish-release.sh | \
    /usr/bin/cut -d: -f1)"
PAGES_LINE="$(/usr/bin/grep -n 'push --atomic origin HEAD:main' scripts/publish-release.sh | \
    /usr/bin/cut -d: -f1 | /usr/bin/tail -1)"
UPDATE_LINE="$(/usr/bin/grep -n '^"\$ROOT/scripts/verify-sparkle-update-integration.sh"' \
    scripts/publish-release.sh | /usr/bin/cut -d: -f1 | /usr/bin/tail -1)"
PUBLISH_LINE="$(/usr/bin/grep -n 'draft=false' scripts/publish-release.sh | \
    /usr/bin/cut -d: -f1 | /usr/bin/tail -1)"
(( DRAFT_LINE < PAGES_LINE && PAGES_LINE < UPDATE_LINE && UPDATE_LINE < PUBLISH_LINE )) || {
    print -u2 "release transaction must draft, push Pages, prove a real update, then publish"
    exit 1
}
[[ "$(/usr/bin/grep -c './scripts/verify-build-host.sh' .github/workflows/ci.yml)" == 3 ]]
[[ "$(/usr/bin/grep -c './scripts/verify-build-host.sh' .github/workflows/release.yml)" == 4 ]]
[[ "$(/usr/bin/grep -c 'runs-on: macos-26-xlarge' .github/workflows/ci.yml)" == 1 ]]
[[ "$(/usr/bin/grep -c 'runs-on: macos-26-xlarge' .github/workflows/release.yml)" == 1 ]]
[[ "$(/usr/bin/grep -c -- 'verify-build-host.sh --performance' .github/workflows/ci.yml)" == 1 ]]
[[ "$(/usr/bin/grep -c -- 'verify-build-host.sh --performance' .github/workflows/release.yml)" == 1 ]]
/usr/bin/swiftc -typecheck scripts/generate-info-plist.swift
/usr/bin/swiftc -typecheck scripts/atomic-app-replacer.swift
/usr/bin/swiftc -typecheck scripts/verify-update-feed.swift
/usr/bin/swiftc -typecheck scripts/verify-localizations.swift
scripts/app-bundle-builder.sh --self-test
scripts/app-bundle-signer.sh --self-test
scripts/verify-app.sh --self-test
/usr/bin/python3 scripts/verify-runtime-interface-receipt.py --self-test
/usr/bin/swift scripts/atomic-app-replacer.swift --self-test
/usr/bin/env \
    CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$ROOT/.build/module-cache}" \
    SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$ROOT/.build/module-cache}" \
    scripts/install-app.sh --self-test
scripts/publish-release.sh --self-test
scripts/verify-promotion-checkout.sh --self-test
scripts/reserve-release-tag.sh --self-test
scripts/verify-diagram-renderer-provenance.sh --self-test
scripts/package_release_evidence.py --self-test
scripts/run-presentation-fidelity-corpus.sh --self-test
scripts/verify-sparkle-update-integration.sh --self-test
/usr/bin/swift scripts/verify-update-feed.swift --self-test

EVIDENCE_GATE_PROBE="$ROOT/.build/release-tools/evidence-gate-probe"
EVIDENCE_GATE_LOG="$ROOT/.build/release-tools/evidence-gate.log"
EVIDENCE_GATE_EXPECTED="$ROOT/.build/release-tools/evidence-gate.expected"
cat > "$EVIDENCE_GATE_PROBE" <<'EOF'
#!/bin/sh
printf '%s\n' "$1" >> "$ONEVIEW_GATE_LOG"
case " $ONEVIEW_FAIL_GATES " in
    *" $1 "*) exit 1 ;;
esac
EOF
/bin/chmod 700 "$EVIDENCE_GATE_PROBE"
printf '%s\n' benchmark diagram-benchmark text-benchmark native-presentation-benchmark \
    presentation-parity presentation-fidelity presentation-trace-evidence > "$EVIDENCE_GATE_EXPECTED"
: > "$EVIDENCE_GATE_LOG"
if ONEVIEW_GATE_LOG="$EVIDENCE_GATE_LOG" \
    ONEVIEW_FAIL_GATES='diagram-benchmark presentation-fidelity' \
    make -s release-evidence-gates RELEASE_EVIDENCE_MAKE="$EVIDENCE_GATE_PROBE" >/dev/null 2>&1; then
    print -u2 "release evidence orchestration accepted failing gates"
    exit 1
fi
/usr/bin/diff -u "$EVIDENCE_GATE_EXPECTED" "$EVIDENCE_GATE_LOG"
: > "$EVIDENCE_GATE_LOG"
ONEVIEW_GATE_LOG="$EVIDENCE_GATE_LOG" ONEVIEW_FAIL_GATES='' \
    make -s release-evidence-gates RELEASE_EVIDENCE_MAKE="$EVIDENCE_GATE_PROBE" >/dev/null
/usr/bin/diff -u "$EVIDENCE_GATE_EXPECTED" "$EVIDENCE_GATE_LOG"

OUTPUT="$ROOT/.build/release-tools/Info.plist"
INFO_PLIST_LOCALIZATIONS="$ROOT/.build/release-tools/InfoPlistResources"
/bin/mkdir -p "${OUTPUT:h}"
/bin/rm -rf "$INFO_PLIST_LOCALIZATIONS"
/usr/bin/swift scripts/generate-info-plist.swift Resources/Info.plist \
    Sources/OneView/Resources/SupportedFormats.json \
    Sources/OneView/Resources/Localizable.xcstrings \
    "$OUTPUT" "$INFO_PLIST_LOCALIZATIONS"
/usr/bin/plutil -lint "$OUTPUT" >/dev/null
[[ "$(/usr/bin/plutil -extract CFBundleDocumentTypes raw "$OUTPUT")" == 5 ]]
for contract in \
    '0:format.category.images:Viewer:Default' \
    '1:format.category.pdf:Viewer:Default' \
    '2:format.category.video:Viewer:Default' \
    '3:format.category.text:Editor:Default'; do
    IFS=: read -r index typeName role rank <<< "$contract"
    [[ "$(/usr/bin/plutil -extract "CFBundleDocumentTypes.$index.CFBundleTypeName" raw "$OUTPUT")" == "$typeName" ]]
    [[ "$(/usr/bin/plutil -extract "CFBundleDocumentTypes.$index.CFBundleTypeRole" raw "$OUTPUT")" == "$role" ]]
    [[ "$(/usr/bin/plutil -extract "CFBundleDocumentTypes.$index.LSHandlerRank" raw "$OUTPUT")" == "$rank" ]]
done
[[ "$(/usr/bin/plutil -extract CFBundleDocumentTypes.4.LSHandlerRank raw "$OUTPUT")" == Alternate ]]
[[ "$(/usr/bin/plutil -extract CFBundleDocumentTypes.4.CFBundleTypeExtensions.0 raw "$OUTPUT")" == html ]]
[[ "$(/usr/bin/plutil -extract UTExportedTypeDeclarations.0.UTTypeIdentifier raw "$OUTPUT")" == com.oneview.mermaid ]]
[[ "$(/usr/bin/plutil -extract UTExportedTypeDeclarations.0.UTTypeDescription raw "$OUTPUT")" == format.exported.mermaid ]]
for language in en ru; do
    strings="$INFO_PLIST_LOCALIZATIONS/$language.lproj/InfoPlist.strings"
    /usr/bin/plutil -lint "$strings" >/dev/null
    [[ -n "$(/usr/libexec/PlistBuddy -c 'Print :format.category.images' "$strings")" ]]
    [[ -n "$(/usr/libexec/PlistBuddy -c 'Print :format.exported.mermaid' "$strings")" ]]
done
[[ "$(/usr/libexec/PlistBuddy -c 'Print :format.category.images' \
    "$INFO_PLIST_LOCALIZATIONS/en.lproj/InfoPlist.strings")" == Images ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :format.category.images' \
    "$INFO_PLIST_LOCALIZATIONS/ru.lproj/InfoPlist.strings")" == Изображения ]]
if /usr/bin/plutil -extract CFBundleDocumentTypes.4.LSItemContentTypes raw "$OUTPUT" >/dev/null 2>&1; then
    print -u2 "explicit HTML declaration must not claim a broad content type"
    exit 1
fi

LOCALIZATIONS="$ROOT/.build/release-tools/Localizations"
/bin/rm -rf "$LOCALIZATIONS"
/bin/mkdir -p "$LOCALIZATIONS"
/usr/bin/xcrun xcstringstool compile Sources/OneView/Resources/Localizable.xcstrings \
    --output-directory "$LOCALIZATIONS"
LOCALIZATION_VERIFIER="$ROOT/.build/release-tools/verify-localizations"
/usr/bin/swiftc scripts/verify-localizations.swift -o "$LOCALIZATION_VERIFIER"
for language in en ru; do
    "$LOCALIZATION_VERIFIER" \
        Sources/OneView/Resources/Localizable.xcstrings "$LOCALIZATIONS" \
        -AppleLanguages "($language)"
done

if ONEVIEW_CODESIGN_IDENTITY=unexpected scripts/package-app.sh release development >/dev/null 2>&1; then
    print -u2 "development packaging accepted a signing identity override"
    exit 1
fi
if ONEVIEW_CODESIGN_IDENTITY=unexpected ONEVIEW_SPARKLE_PUBLIC_KEY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA= \
    scripts/package-app.sh release distribution >/dev/null 2>&1; then
    print -u2 "distribution packaging accepted the wrong identity"
    exit 1
fi
echo "Release tooling self-test passed"
