// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Equaliser",
    platforms: [.macOS("14.2")], // Core Audio process taps need macOS 14.2+
    products: [
        .executable(name: "eqo", targets: ["Equaliser"]),
    ],
    targets: [
        // Pure DSP: filters, settings, presets and the real-time processor. No UI, no HAL.
        .target(name: "EQCore"),
        // Menu bar app: Core Audio tap + aggregate device plumbing and the SwiftUI interface.
        .executableTarget(name: "Equaliser", dependencies: ["EQCore"]),
        .testTarget(name: "EQCoreTests", dependencies: ["EQCore"]),
    ],
    swiftLanguageModes: [.v5]
)
