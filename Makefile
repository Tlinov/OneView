.PHONY: format lint source-preflight architecture-verify concurrency-verify test test-all test-tsan build app \
	distribution-app install default benchmark diagram-benchmark text-benchmark \
	native-presentation-benchmark presentation-parity presentation-fidelity \
	presentation-trace presentation-trace-evidence release-evidence-gates \
	trace-tools-verify diagram-renderer-build diagram-renderer-verify \
	diagram-renderer-reproducibility \
	release-tools-verify verify verify-product release-dry-run notarize release release-verify

RELEASE_EVIDENCE_GATES := benchmark diagram-benchmark text-benchmark \
	native-presentation-benchmark presentation-parity presentation-fidelity \
	presentation-trace-evidence
RELEASE_EVIDENCE_MAKE ?= $(MAKE)
# Formatting and lint verdicts belong to the pinned tool versions, never to
# whatever newer swiftformat/swiftlint happens to be first on a host PATH.
SOURCE_TOOLS_PATH = PATH="$$(./scripts/install-source-check-tools.sh):$$PATH"

format:
	$(SOURCE_TOOLS_PATH) swiftformat --swift-version 6.0 Sources Tests scripts/*.swift scripts/idle-cpu-sampler/*.swift scripts/presentation-trace-analyzer/*.swift Package.swift

lint:
	$(SOURCE_TOOLS_PATH) swiftformat --lint --swift-version 6.0 Sources Tests scripts/*.swift scripts/idle-cpu-sampler/*.swift scripts/presentation-trace-analyzer/*.swift Package.swift
	$(SOURCE_TOOLS_PATH) swiftlint lint --strict --quiet --cache-path .build/swiftlint-cache Sources Tests
	$(SOURCE_TOOLS_PATH) actionlint

architecture-verify:
	/usr/bin/python3 scripts/verify-architecture-boundaries.py --self-test
	/usr/bin/python3 scripts/verify-architecture-boundaries.py
	/usr/bin/python3 scripts/run-isolated-swift-test.py --self-test
	zsh -n scripts/publish-release.sh scripts/release-publisher/*.sh

source-preflight:
	/usr/bin/env python3 scripts/verify-source-preflight.py
	/usr/bin/env python3 scripts/verify-ci-workflow.py
	/usr/bin/env python3 scripts/verify-release-workflow.py

concurrency-verify:
	mkdir -p .build/ModuleCache .build/ConcurrencyHome
	HOME="$(CURDIR)/.build/ConcurrencyHome" CLANG_MODULE_CACHE_PATH="$(CURDIR)/.build/ModuleCache" SWIFTPM_MODULECACHE_OVERRIDE="$(CURDIR)/.build/ModuleCache" swift build --disable-sandbox --build-tests -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors

test:
	@if [ -n "$$SUITE" ]; then ./scripts/run-test-gates.py --suite "$$SUITE"; \
	else ./scripts/run-test-gates.py --changed "$$BASE"; fi

test-all:
	./scripts/run-test-gates.py --lane all

test-tsan:
	./scripts/run-test-gates.py --lane all --sanitize

build:
	swift build -c release

app:
	./scripts/package-app.sh release development

distribution-app:
	./scripts/package-app.sh release distribution

install: app
	./scripts/install-app.sh --policy=development "$(CURDIR)/Build/OneView.app" /Applications/OneView.app

default: install
	./scripts/make-default-app.sh /Applications/OneView.app "$(CURDIR)/Build/OneView.app"

benchmark:
	./scripts/prepare-benchmark-corpus.sh
	ONEVIEW_BENCHMARK=1 \
	ONEVIEW_BENCHMARK_CORPUS="$(CURDIR)/Build/Benchmarks/ExternalCorpus" \
	ONEVIEW_BENCHMARK_OUTPUT="$(CURDIR)/Build/Benchmarks/latest.json" \
	ONEVIEW_BENCHMARK_COMMIT="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)" \
	./scripts/run-isolated-swift-test.py --label performance-benchmark -- \
		swift test -c release --filter PerformanceBenchmarkTests


diagram-benchmark:
	@set -eu; \
	partial="$(CURDIR)/Build/Benchmarks/diagram-renderer-official.json"; \
	trap 'rm -f "$$partial"' EXIT; \
	ONEVIEW_DIAGRAM_BENCHMARK=1 \
	ONEVIEW_DIAGRAM_BENCHMARK_LANE=official \
	ONEVIEW_DIAGRAM_BENCHMARK_LANE_OUTPUT="$$partial" \
	ONEVIEW_DIAGRAM_BENCHMARK_COMMIT="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)" \
		./scripts/run-isolated-swift-test.py --label diagram-official -- \
			swift test -c release --filter DiagramRendererBenchmarkTests; \
	ONEVIEW_DIAGRAM_BENCHMARK=1 \
	ONEVIEW_DIAGRAM_BENCHMARK_LANE=hybrid \
	ONEVIEW_DIAGRAM_BENCHMARK_OFFICIAL_INPUT="$$partial" \
	ONEVIEW_DIAGRAM_BENCHMARK_OUTPUT="$(CURDIR)/Build/Benchmarks/diagram-renderer-latest.json" \
	ONEVIEW_DIAGRAM_BENCHMARK_COMMIT="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)" \
		./scripts/run-isolated-swift-test.py --label diagram-hybrid -- \
			swift test -c release --filter DiagramRendererBenchmarkTests

text-benchmark:
	ONEVIEW_TEXT_BENCHMARK=1 \
	ONEVIEW_TEXT_BENCHMARK_OUTPUT="$(CURDIR)/Build/Benchmarks/text-document-latest.json" \
	ONEVIEW_TEXT_BENCHMARK_COMMIT="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)" \
	./scripts/run-isolated-swift-test.py --label text-benchmark -- \
		swift test -c release --filter TextDocumentBenchmarkTests

native-presentation-benchmark:
	@set -eu; \
	partial_dir="$(CURDIR)/Build/Benchmarks/native-presentation-partials"; \
	rm -rf "$$partial_dir"; mkdir -p "$$partial_dir"; \
	commit="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)"; \
	for family in pdf svg video systemPreview; do \
		ONEVIEW_NATIVE_PRESENTATION_BENCHMARK=1 \
		ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_MODE="$$family" \
		ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_PARTIAL_DIRECTORY="$$partial_dir" \
		ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_COMMIT="$$commit" \
		./scripts/run-isolated-swift-test.py --label "native-presentation-$$family" -- \
			swift test -c release --filter NativePresentationBenchmarkTests; \
	done; \
	ONEVIEW_NATIVE_PRESENTATION_BENCHMARK=1 \
	ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_MODE=aggregate \
	ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_PARTIAL_DIRECTORY="$$partial_dir" \
	ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_OUTPUT="$(CURDIR)/Build/Benchmarks/native-presentations-latest.json" \
	ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_COMMIT="$$commit" \
	./scripts/run-isolated-swift-test.py --label native-presentation-aggregate -- \
		swift test -c release --filter NativePresentationBenchmarkTests

presentation-parity:
	ONEVIEW_PRESENTATION_PARITY=1 \
	ONEVIEW_PRESENTATION_PARITY_OUTPUT="$(CURDIR)/Build/Benchmarks/presentation-parity-latest.json" \
	ONEVIEW_PRESENTATION_PARITY_COMMIT="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)" \
	./scripts/run-isolated-swift-test.py --label presentation-parity -- \
		swift test -c release --filter PresentationParityReleaseTests

presentation-fidelity:
	ONEVIEW_FIDELITY_CORPUS="$(CURDIR)/Benchmarks/PresentationFidelityCorpus.json" \
	ONEVIEW_FIDELITY_OUTPUT="$(CURDIR)/Build/Benchmarks/presentation-fidelity-latest.json" \
	ONEVIEW_FIDELITY_LEDGER="$(CURDIR)/Build/Benchmarks/presentation-fidelity-execution.json" \
	ONEVIEW_FIDELITY_COMMIT="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)" \
	./scripts/run-presentation-fidelity-corpus.sh --run

presentation-trace: install
	./scripts/profile-presentations.sh

presentation-trace-evidence:
	rm -rf "$(CURDIR)/Build/Benchmarks/presentation-trace"
	ONEVIEW_PRESENTATION_PROFILE_OUTPUT_DIR="$(CURDIR)/Build/Benchmarks/presentation-trace" \
	$(MAKE) presentation-trace

release-evidence-gates:
	@set -u; failures=""; \
	for gate in $(RELEASE_EVIDENCE_GATES); do \
		echo "=== release evidence gate: $$gate ==="; \
		if ! $(RELEASE_EVIDENCE_MAKE) "$$gate"; then failures="$$failures $$gate"; fi; \
	done; \
	if [ -n "$$failures" ]; then \
		echo "Release evidence gates failed:$$failures" >&2; \
		exit 2; \
	fi

trace-tools-verify:
	@grep -qx 'setopt NO_BG_NICE' scripts/profile-presentations.sh
	mkdir -p .build/ModuleCache .build/TraceToolsHome
	zsh -o NO_BG_NICE -n scripts/profile-presentations.sh
	HOME="$(CURDIR)/.build/TraceToolsHome" CLANG_MODULE_CACHE_PATH="$(CURDIR)/.build/ModuleCache" SWIFT_MODULE_CACHE_PATH="$(CURDIR)/.build/ModuleCache" swiftc -typecheck scripts/generate-presentation-trace-corpus.swift
	HOME="$(CURDIR)/.build/TraceToolsHome" CLANG_MODULE_CACHE_PATH="$(CURDIR)/.build/ModuleCache" SWIFT_MODULE_CACHE_PATH="$(CURDIR)/.build/ModuleCache" swiftc -typecheck scripts/presentation-trace-analyzer/*.swift
	HOME="$(CURDIR)/.build/TraceToolsHome" CLANG_MODULE_CACHE_PATH="$(CURDIR)/.build/ModuleCache" SWIFT_MODULE_CACHE_PATH="$(CURDIR)/.build/ModuleCache" ./scripts/build-idle-cpu-sampler.sh .build/oneview-process-sampler
	/usr/sbin/taskpolicy -c background .build/oneview-process-sampler --self-test
	HOME="$(CURDIR)/.build/TraceToolsHome" CLANG_MODULE_CACHE_PATH="$(CURDIR)/.build/ModuleCache" SWIFT_MODULE_CACHE_PATH="$(CURDIR)/.build/ModuleCache" swiftc Sources/OneViewApplication/App/PresentationTraceWireProtocol.swift Sources/OneViewApplication/App/PresentationTraceNamedPipe.swift scripts/oneview-presentation-trace-client.swift -o .build/oneview-presentation-trace-client
	.build/oneview-presentation-trace-client --self-test
	HOME="$(CURDIR)/.build/TraceToolsHome" CLANG_MODULE_CACHE_PATH="$(CURDIR)/.build/ModuleCache" SWIFT_MODULE_CACHE_PATH="$(CURDIR)/.build/ModuleCache" ./scripts/run-presentation-trace-analyzer.sh --self-test

release-tools-verify:
	./scripts/verify-release-tools.sh

diagram-renderer-build:
	cd scripts/diagram-renderer && npm ci && npm run build && npm run verify

diagram-renderer-verify:
	cd scripts/diagram-renderer && npm ci && npm run verify

diagram-renderer-reproducibility:
	./scripts/verify-diagram-renderer-provenance.sh

verify: verify-product diagram-renderer-verify

verify-product: lint architecture-verify concurrency-verify trace-tools-verify release-tools-verify test-all app
	./scripts/verify-app-runtime.sh Build/OneView.app

release-dry-run: verify
	./scripts/release-app.sh --dry-run --reuse-app

notarize:
	./scripts/release-app.sh --notarize

release: notarize
	./scripts/publish-release.sh --dry-run

release-verify: diagram-renderer-reproducibility verify-product release-evidence-gates
	./scripts/package_release_evidence.py collect
