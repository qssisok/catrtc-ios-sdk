// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CatRTCKit",
    platforms: [
        .iOS(.v14),
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "CatRTCKit",
            targets: ["CatRTCKit"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/livekit/client-sdk-swift-xcframework.git", exact: "2.21.0")
    ],
    targets: [
        .target(
            name: "CatRTCKit",
            dependencies: [.product(name: "LiveKit", package: "client-sdk-swift-xcframework")],
            path: "Sources"
        ),
        .testTarget(
            name: "CatRTCKitTests",
            dependencies: ["CatRTCKit", .product(name: "LiveKit", package: "client-sdk-swift-xcframework")],
            path: "Tests/CatRTCKitTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
