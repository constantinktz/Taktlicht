// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Taktlicht",
    platforms: [.macOS("14.4")],
    targets: [
        .target(name: "LightModel"),
        .target(name: "LightCore", dependencies: ["LightModel"]),
        .target(name: "HueLink", dependencies: ["LightModel"]),
        .target(name: "SystemAudio", dependencies: ["LightModel"]),
        .executableTarget(name: "taktlicht", dependencies: ["LightModel", "LightCore"]),
        .executableTarget(name: "TaktlichtApp", dependencies: ["LightModel", "LightCore", "HueLink", "SystemAudio"]),
        .testTarget(name: "SystemAudioTests", dependencies: ["SystemAudio"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "LightCoreTests", dependencies: ["LightCore", "LightModel"]),
        .testTarget(name: "HueLinkTests", dependencies: ["HueLink", "LightModel"]),
    ],
    swiftLanguageModes: [.v5]
)
