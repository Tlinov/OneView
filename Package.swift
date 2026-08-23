// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "OneView",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "OneViewKit", targets: ["OneView"]),
        .executable(name: "OneView", targets: ["OneViewApp"]),
    ],
    targets: [
        .target(
            name: "OneView",
            path: "Sources/OneView",
            resources: [
                .copy("Resources/DocumentRenderer"),
                .copy("Resources/ReleasePerformanceBudgets.json"),
                .copy("Resources/SupportedFormats.json"),
                .process("Resources/Localizable.xcstrings"),
            ]
        ),
        .target(
            name: "OneViewApplication",
            dependencies: ["OneView"],
            path: "Sources/OneViewApplication"
        ),
        .executableTarget(
            name: "OneViewApp",
            dependencies: [
                "OneViewApplication",
                "Sparkle",
            ],
            path: "Sources/OneViewApp"
        ),
        .binaryTarget(
            name: "Sparkle",
            path: "Vendor/Sparkle.xcframework"
        ),
        .target(
            name: "OneViewTestSupport",
            dependencies: ["OneView"],
            path: "Tests/OneViewTestSupport"
        ),
        .testTarget(
            name: "OneViewCoreTests",
            dependencies: ["OneView", "OneViewTestSupport"],
            path: "Tests/OneViewTests",
            exclude: ["Application", "Native"],
            sources: ["Core"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "OneViewApplicationTests",
            dependencies: ["OneView", "OneViewApplication", "OneViewTestSupport"],
            path: "Tests/OneViewTests",
            exclude: ["Core", "Native"],
            sources: ["Application"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "OneViewNativePresentationTests",
            dependencies: ["OneView", "OneViewApplication", "OneViewTestSupport"],
            path: "Tests/OneViewTests",
            exclude: ["Application", "Core"],
            sources: ["Native"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
