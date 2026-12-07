// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Huddle",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "HuddleCore",
            path: "Sources/HuddleCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "Huddle",
            dependencies: ["HuddleCore"],
            path: "Sources/Huddle"
        ),
        .testTarget(
            name: "HuddleCoreTests",
            dependencies: ["HuddleCore"],
            path: "Tests/HuddleCoreTests"
        ),
    ]
)
