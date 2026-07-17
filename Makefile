.PHONY: format lint test build app verify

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

verify: lint test app
	plutil -lint Build/Imagen.app/Contents/Info.plist
	codesign --verify --deep --strict Build/Imagen.app
