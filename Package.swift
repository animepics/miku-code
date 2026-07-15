// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MikuCodeApp",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MikuCodeApp", targets: ["MikuCodeApp"])
    ],
    targets: [
        .executableTarget(
            name: "MikuCodeApp",
            resources: [.process("Assets")]
        ),
        .testTarget(
            name: "MikuCodeAppTests",
            dependencies: ["MikuCodeApp"]
        )
    ]
)
