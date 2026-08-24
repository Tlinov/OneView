#!/bin/zsh
set -euo pipefail

ROOT=${0:A:h:h}
OUTPUT=${1:?usage: build-idle-cpu-sampler.sh OUTPUT}
TOOL_ROOT="$ROOT/scripts/idle-cpu-sampler"

swiftc \
  "$TOOL_ROOT/ProcessSchema.swift" \
  "$TOOL_ROOT/IdleCPUCollector.swift" \
  "$TOOL_ROOT/CriticalSamplingTimer.swift" \
  "$TOOL_ROOT/ResidentProcessCohort.swift" \
  "$TOOL_ROOT/ResidentSampleStream.swift" \
  "$TOOL_ROOT/ResidentMemoryCollector.swift" \
  "$TOOL_ROOT/SamplerSelfTests.swift" \
  "$TOOL_ROOT/main.swift" \
  -o "$OUTPUT"
