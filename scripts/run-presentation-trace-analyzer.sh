#!/bin/zsh
set -euo pipefail

ROOT=${0:A:h:h}
TOOL_ROOT="$ROOT/scripts/presentation-trace-analyzer"
BUILD_ROOT=$(mktemp -d "${TMPDIR:-/private/tmp}/oneview-trace-analyzer.XXXXXX")
trap 'rm -rf "$BUILD_ROOT"' EXIT HUP INT TERM

swiftc \
  "$TOOL_ROOT/TraceReceiptSchema.swift" \
  "$TOOL_ROOT/TraceBudgets.swift" \
  "$TOOL_ROOT/TraceAnalyzer.swift" \
  "$TOOL_ROOT/TraceAnalyzerSelfTests.swift" \
  "$TOOL_ROOT/TraceAnalyzerFixtures.swift" \
  "$TOOL_ROOT/main.swift" \
  -o "$BUILD_ROOT/analyze-presentation-trace"

"$BUILD_ROOT/analyze-presentation-trace" "$@"
