// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Imagen",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Imagen", targets: ["Imagen"]),
    ],
    targets: [
        .executableTarget(
            name: "Imagen",
            path: "Sources/Imagen",
            resources: [.copy("Resources")]
        ),
        .testTarget(
            name: "ImagenTests",
            dependencies: ["Imagen"],
            path: "Tests/ImagenTests"
        ),
    ]
)
