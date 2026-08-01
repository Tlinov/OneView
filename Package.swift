// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Imagen",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "ImagenKit", targets: ["Imagen"]),
        .executable(name: "Imagen", targets: ["ImagenApp"]),
    ],
    targets: [
        .target(
            name: "Imagen",
            path: "Sources/Imagen",
            resources: [.copy("Resources")]
        ),
        .executableTarget(
            name: "ImagenApp",
            dependencies: ["Imagen"],
            path: "Sources/ImagenApp"
        ),
        .testTarget(
            name: "ImagenTests",
            dependencies: ["Imagen"],
            path: "Tests/ImagenTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
