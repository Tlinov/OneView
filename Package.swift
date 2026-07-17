// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "Imagen",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Imagen", targets: ["Imagen"]),
    ],
    targets: [
        .executableTarget(
            name: "Imagen",
            path: "Sources/Imagen"
        ),
        .testTarget(
            name: "ImagenTests",
            dependencies: ["Imagen"],
            path: "Tests/ImagenTests"
        ),
    ]
)
