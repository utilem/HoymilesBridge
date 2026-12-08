// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HoymilesBridge",
    defaultLocalization: "en",
    platforms: [.macOS(.v14), .iOS(.v17), .watchOS(.v10)],
    products: [
        .library(name: "HoymilesKit", targets: ["HoymilesKit"]),
        .library(name: "HAPKit", targets: ["HAPKit"]),
        .library(name: "SolarStore", targets: ["SolarStore"]),
        .library(name: "SolarUI", targets: ["SolarUI"]),
        .executable(name: "hoymiles", targets: ["hoymiles"]),
    ],
    targets: [
        // Protocol + TCP client. No third-party dependencies.
        .target(name: "HoymilesKit"),
        // HomeKit Accessory Protocol server, built on CryptoKit + Network.framework only.
        .target(name: "HAPKit", exclude: ["ARCHITECTURE.md"]),
        // SwiftData model for the daily power curve, shared by macOS, iOS and watchOS.
        .target(name: "SolarStore", dependencies: ["HoymilesKit"]),
        // SwiftUI views (power curve, history) shared by the macOS and iOS apps.
        .target(name: "SolarUI", dependencies: ["SolarStore"], resources: [.process("Resources")]),
        // Small CLI to poll the inverter from the terminal.
        .executableTarget(name: "hoymiles", dependencies: ["HoymilesKit"]),
        .testTarget(name: "HoymilesKitTests", dependencies: ["HoymilesKit"]),
        .testTarget(name: "HAPKitTests", dependencies: ["HAPKit"]),
        .testTarget(name: "SolarStoreTests", dependencies: ["SolarStore", "HoymilesKit"]),
    ]
)
