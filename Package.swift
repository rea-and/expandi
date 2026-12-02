// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Expandi",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "Expandi",
            path: "Sources/Expandi"
        ),
        .testTarget(
            name: "ExpandiTests",
            dependencies: ["Expandi"],
            path: "Tests/ExpandiTests"
        ),
    ]
)
