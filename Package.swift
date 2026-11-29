// swift-tools-version: 6.0
import PackageDescription

// Layering (see AGENTS.md "Architecture"):
//   DhikrCore     — pure Foundation logic, portable (macOS + iOS, compile-verified)
//   DhikrAppleML  — CoreML Nawah transcriber + Silero VAD, shared by Apple platforms
//   DhikrAudioMac — CoreAudio/AVCaptureSession capture + device routing, macOS-only
//   DhikrApp      — macOS menu-bar shell
let package = Package(
    name: "Dhikr",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "DhikrCore", targets: ["DhikrCore"]),
        .library(name: "DhikrAppleML", targets: ["DhikrAppleML"]),
        .executable(name: "dhikr", targets: ["DhikrApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
    ],
    targets: [
        .target(name: "DhikrCore"),
        .target(name: "DhikrAppleML", dependencies: ["DhikrCore"]),
        .target(name: "DhikrAudioMac"),
        .executableTarget(
            name: "DhikrApp",
            dependencies: ["DhikrCore", "DhikrAppleML", "DhikrAudioMac", .product(name: "Sparkle", package: "Sparkle")]
        ),
        .testTarget(name: "DhikrCoreTests", dependencies: ["DhikrCore"]),
        .testTarget(name: "DhikrAudioMacTests", dependencies: ["DhikrAudioMac"])
    ]
)
