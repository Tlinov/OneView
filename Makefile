.PHONY: format lint test build app install default benchmark diagram-benchmark text-benchmark native-presentation-benchmark presentation-trace trace-tools-verify diagram-renderer-build diagram-renderer-verify verify release-verify

format:
	swiftformat --swift-version 6.0 Sources Tests scripts/*.swift Package.swift

lint:
	swiftformat --lint --swift-version 6.0 Sources Tests scripts/*.swift Package.swift
	swiftlint lint --strict --quiet --cache-path .build/swiftlint-cache Sources Tests

test:
	SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 swift test

build:
	swift build -c release

app:
	./scripts/package-app.sh release

install: app
	./scripts/install-app.sh "$(CURDIR)/Build/OneView.app" /Applications/OneView.app

default: install
	./scripts/make-default-app.sh /Applications/OneView.app "$(CURDIR)/Build/OneView.app"

benchmark:
	./scripts/prepare-benchmark-corpus.sh
	ONEVIEW_BENCHMARK=1 \
	ONEVIEW_BENCHMARK_CORPUS="$(CURDIR)/Build/Benchmarks/ExternalCorpus" \
	ONEVIEW_BENCHMARK_OUTPUT="$(CURDIR)/Build/Benchmarks/latest.json" \
	ONEVIEW_BENCHMARK_COMMIT="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)" \
	swift test -c release --filter PerformanceBenchmarkTests


diagram-benchmark:
	@set -eu; \
	partial="$(CURDIR)/Build/Benchmarks/diagram-renderer-official.json"; \
	trap 'rm -f "$$partial"' EXIT; \
	ONEVIEW_DIAGRAM_BENCHMARK=1 \
	ONEVIEW_DIAGRAM_BENCHMARK_LANE=official \
	ONEVIEW_DIAGRAM_BENCHMARK_LANE_OUTPUT="$$partial" \
	ONEVIEW_DIAGRAM_BENCHMARK_COMMIT="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)" \
	swift test -c release --filter DiagramRendererBenchmarkTests; \
	ONEVIEW_DIAGRAM_BENCHMARK=1 \
	ONEVIEW_DIAGRAM_BENCHMARK_LANE=hybrid \
	ONEVIEW_DIAGRAM_BENCHMARK_OFFICIAL_INPUT="$$partial" \
	ONEVIEW_DIAGRAM_BENCHMARK_OUTPUT="$(CURDIR)/Build/Benchmarks/diagram-renderer-latest.json" \
	ONEVIEW_DIAGRAM_BENCHMARK_COMMIT="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)" \
	swift test -c release --filter DiagramRendererBenchmarkTests

text-benchmark:
	ONEVIEW_TEXT_BENCHMARK=1 \
	ONEVIEW_TEXT_BENCHMARK_OUTPUT="$(CURDIR)/Build/Benchmarks/text-document-latest.json" \
	ONEVIEW_TEXT_BENCHMARK_COMMIT="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)" \
	swift test -c release --filter TextDocumentBenchmarkTests

native-presentation-benchmark:
	ONEVIEW_NATIVE_PRESENTATION_BENCHMARK=1 \
	ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_OUTPUT="$(CURDIR)/Build/Benchmarks/native-presentations-latest.json" \
	ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_COMMIT="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)" \
	swift test -c release --filter NativePresentationBenchmarkTests

presentation-trace: install
	./scripts/profile-presentations.sh

trace-tools-verify:
	zsh -n scripts/profile-presentations.sh
	swiftc -typecheck scripts/generate-presentation-trace-corpus.swift
	swiftc -typecheck scripts/analyze-presentation-trace.swift
	swift scripts/analyze-presentation-trace.swift --self-test

diagram-renderer-build:
	cd scripts/diagram-renderer && npm ci && npm run build && npm run verify

diagram-renderer-verify:
	cd scripts/diagram-renderer && npm run verify

verify: lint trace-tools-verify test app diagram-renderer-verify
	plutil -lint Build/OneView.app/Contents/Info.plist
	codesign --verify --deep --strict Build/OneView.app

release-verify: verify benchmark diagram-benchmark text-benchmark native-presentation-benchmark presentation-trace
