// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LiteProxy",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "LiteProxy", targets: ["LiteProxy"])
    ],
    targets: [
        .executableTarget(
            name: "LiteProxy",
            path: "Sources/LiteProxy"
        )
    ]
)
