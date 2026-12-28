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
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.99.6")
    ],
    targets: [
        .executableTarget(
            name: "VibeGit",
            dependencies: [
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            path: "Sources/VibeGit"
        ),
        .testTarget(
            name: "VibeGitTests",
            dependencies: ["VibeGit"],
            path: "Tests/VibeGitTests",
            resources: [
                .copy("Fixtures")
            ]
        )
    ]
)
