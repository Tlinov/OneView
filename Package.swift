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
        .testTarget(
            name: "OneViewTests",
            dependencies: ["OneView", "OneViewApplication"],
            path: "Tests/OneViewTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
