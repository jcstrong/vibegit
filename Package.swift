// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GitWish",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "GitWish", targets: ["GitWish"]),
        .executable(name: "gitwish-cli", targets: ["GitWishCLI"]),
        .library(name: "GitWishCore", targets: ["GitWishCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.99.6"),
        .package(url: "https://github.com/swiftlang/swift-cmark.git", from: "0.9.0")
    ],
    targets: [
        .target(
            name: "GitWishCore",
            dependencies: [
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark")
            ],
            path: "Sources/GitWishCore"
        ),
        .executableTarget(
            name: "GitWish",
            dependencies: [
                "GitWishCore",
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            path: "Sources/GitWish",
            resources: [
                .copy("Resources/MarkdownWeb")
            ]
        ),
        .executableTarget(
            name: "GitWishCLI",
            dependencies: [
                "GitWishCore"
            ],
            path: "Sources/GitWishCLI"
        ),
        .testTarget(
            name: "GitWishTests",
            dependencies: ["GitWish", "GitWishCore"],
            path: "Tests/GitWishTests",
            resources: [
                .copy("Fixtures")
            ]
        )
    ]
)
