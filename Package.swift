// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VibeGit",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "VibeGit", targets: ["VibeGit"]),
        .executable(name: "vibegit-cli", targets: ["VibeGitCLI"]),
        .library(name: "VibeGitCore", targets: ["VibeGitCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.99.6"),
        .package(url: "https://github.com/swiftlang/swift-cmark.git", from: "0.9.0")
    ],
    targets: [
        .target(
            name: "VibeGitCore",
            dependencies: [
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark")
            ],
            path: "Sources/VibeGitCore"
        ),
        .executableTarget(
            name: "VibeGit",
            dependencies: [
                "VibeGitCore",
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            path: "Sources/VibeGit",
            resources: [
                .copy("Resources/MarkdownWeb")
            ]
        ),
        .executableTarget(
            name: "VibeGitCLI",
            dependencies: [
                "VibeGitCore"
            ],
            path: "Sources/VibeGitCLI"
        ),
        .testTarget(
            name: "VibeGitTests",
            dependencies: ["VibeGit", "VibeGitCore"],
            path: "Tests/VibeGitTests",
            resources: [
                .copy("Fixtures")
            ]
        )
    ]
)
