// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VibeGit",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "VibeGit", targets: ["VibeGit"])
    ],
    targets: [
        .executableTarget(
            name: "VibeGit",
            path: "Sources/VibeGit"
        ),
        .testTarget(
            name: "VibeGitTests",
            dependencies: ["VibeGit"],
            path: "Tests/VibeGitTests"
        )
    ]
)
