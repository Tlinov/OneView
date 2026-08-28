#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
EVIDENCE="${1:-}"
COMMIT="${2:-}"
FIDELITY="$EVIDENCE/Inputs/PresentationFidelity"
[[ -d "$EVIDENCE/Receipts" && -d "$EVIDENCE/Inputs/PresentationTraceCorpus" ]] || {
    print -u2 "usage: verify-release-evidence-families.sh EVIDENCE_DIRECTORY SOURCE_COMMIT"
    exit 2
}
[[ (${#COMMIT} == 40 || ${#COMMIT} == 64) && "$COMMIT" != *[^0-9a-fA-F]* ]] || {
    print -u2 "release evidence family verification requires an exact source commit"
    exit 2
}

for family in raster diagram text native parity fidelity presentationTrace; do
    [[ -f "$EVIDENCE/Receipts/$family.json" ]] || {
        print -u2 "missing $family family receipt"
        exit 2
    }
done
[[ -f "$EVIDENCE/Inputs/ReleasePerformanceBudgets.json" ]] || {
    print -u2 "missing packaged release performance budget"
    exit 2
}
[[ -f "$FIDELITY/Benchmarks/PresentationFidelityCorpus.json" ]] || {
    print -u2 "missing packaged presentation fidelity corpus"
    exit 2
}
[[ -f "$FIDELITY/Benchmarks/PresentationFidelityFixtures.LICENSE" ]] || {
    print -u2 "missing packaged presentation fidelity license receipt"
    exit 2
}
[[ -f "$FIDELITY/scripts/generate-presentation-fidelity-fixtures.sh" ]] || {
    print -u2 "missing packaged presentation fidelity generator"
    exit 2
}
[[ -d "$FIDELITY/Tests/OneViewTests/Fixtures" ]] || {
    print -u2 "missing packaged presentation fidelity fixtures"
    exit 2
}

swift_test=(swift test -c release)
if [[ "${ONEVIEW_SWIFTPM_DISABLE_SANDBOX:-0}" == 1 ]]; then
    swift_test+=(--disable-sandbox)
fi
swift_test+=(--filter ReleasePerformanceReceiptIdentityTests)

env \
    GITHUB_SHA="$COMMIT" \
    ONEVIEW_BENCHMARK_COMMIT="$COMMIT" \
    ONEVIEW_DIAGRAM_BENCHMARK_COMMIT="$COMMIT" \
    ONEVIEW_TEXT_BENCHMARK_COMMIT="$COMMIT" \
    ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_COMMIT="$COMMIT" \
    ONEVIEW_PRESENTATION_PARITY_COMMIT="$COMMIT" \
    ONEVIEW_FIDELITY_COMMIT="$COMMIT" \
    ONEVIEW_RELEASE_EVIDENCE_VERIFY=1 \
    ONEVIEW_RELEASE_EVIDENCE_DIRECTORY="$EVIDENCE" \
    ONEVIEW_RELEASE_EVIDENCE_COMMIT="${COMMIT:l}" \
    "$ROOT/scripts/run-isolated-swift-test.py" --label release-evidence-families -- \
        "${swift_test[@]}"

"$ROOT/scripts/run-presentation-trace-analyzer.sh" --verify-receipt \
    "$EVIDENCE/Receipts/presentationTrace.json" \
    "$EVIDENCE/Inputs/ReleasePerformanceBudgets.json" \
    "$EVIDENCE/Inputs/PresentationTraceCorpus" \
    "${COMMIT:l}"

print "All release evidence families verified their packaged receipts"
