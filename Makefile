.PHONY: format lint test build app benchmark verify

format:
	swiftformat --swift-version 6.0 Sources Tests scripts/generate-app-icon.swift Package.swift

lint:
	swiftformat --lint --swift-version 6.0 Sources Tests scripts/generate-app-icon.swift Package.swift
	swiftlint lint --strict --quiet Sources Tests

test:
	swift test

build:
	swift build -c release

app:
	./scripts/package-app.sh release

benchmark:
	./scripts/prepare-benchmark-corpus.sh
	IMAGEN_BENCHMARK=1 \
	IMAGEN_BENCHMARK_CORPUS="$(CURDIR)/Build/Benchmarks/ExternalCorpus" \
	IMAGEN_BENCHMARK_OUTPUT="$(CURDIR)/Build/Benchmarks/latest.json" \
	IMAGEN_BENCHMARK_COMMIT="$$(git rev-parse --verify HEAD 2>/dev/null || printf unknown)" \
	swift test -c release --filter PerformanceBenchmarkTests

verify: lint test app
	plutil -lint Build/Imagen.app/Contents/Info.plist
	codesign --verify --deep --strict Build/Imagen.app
