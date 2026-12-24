// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CatRTCKit",
    platforms: [
        .iOS(.v15),
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "CatRTCKit",
            targets: ["CatRTCKit"]
        )
    ],
    targets: [
        .target(
            name: "CatRTCVoice",
            path: "Voice",
            exclude: ["LICENSE-RNNoise"],
            publicHeadersPath: "include"
        ),
        .binaryTarget(
            name: "LiveKit",
            url: "https://github.com/livekit/client-sdk-swift-xcframework/releases/download/2.21.0/LiveKit.xcframework.zip",
            checksum: "e83815fb1fa61c03a3d3781f77ceebf4d81fcc8ae4a57580b3be58ff6a9f1c8d"
        ),
        .binaryTarget(
            name: "LiveKitWebRTC",
            url: "https://github.com/qssisok/catrtc-ios-sdk/releases/download/1.4.0/LiveKitWebRTC.xcframework.zip",
            checksum: "76b5cc79d965157244b6b8e2e5080831e2fbbaa0482cf173d51cc6e32991db37"
        ),
        .binaryTarget(
            name: "RustLiveKitFFI",
            url: "https://github.com/livekit/livekit-ffi-xcframework/releases/download/0.13.4/RustLiveKitFFI.xcframework.zip",
            checksum: "8ce8b56643a331f102ec7dc9430c88e98b02dae05ab31eb6e0e01242632ddb3b"
        ),
        .target(
            name: "CatRTCKit",
            dependencies: ["CatRTCVoice", "LiveKit", "LiveKitWebRTC", "RustLiveKitFFI"],
            path: "Sources"
        ),
        .testTarget(
            name: "CatRTCKitTests",
            dependencies: ["CatRTCKit", "LiveKit", "LiveKitWebRTC", "RustLiveKitFFI"],
            path: "Tests/CatRTCKitTests"
        )
    ],
    swiftLanguageVersions: [.v5]
)
