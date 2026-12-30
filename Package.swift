// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Trax",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.99.0")
    ],
    targets: [
        .executableTarget(
            name: "TraxPTYDaemon",
            path: "Sources/TraxPTYDaemon"
        ),
        .executableTarget(
            name: "Trax",
            dependencies: ["SwiftTerm"],
            path: "Sources/Trax"
        ),
        .testTarget(
            name: "TraxTests",
            dependencies: ["Trax"],
            path: "Tests/TraxTests"
        )
    ]
)
