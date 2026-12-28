// swift-tools-version: 6.2
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "OhMyMidi",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "OMMCore", swiftSettings: v5),
        .target(
            name: "OMMRender",
            dependencies: ["OMMCore"],
            resources: [.copy("Shaders")],
            swiftSettings: v5
        ),
        .executableTarget(
            name: "OhMyMidi",
            dependencies: ["OMMCore", "OMMRender"],
            swiftSettings: v5
        ),
        .testTarget(name: "OMMCoreTests", dependencies: ["OMMCore"], swiftSettings: v5),
        .testTarget(name: "OMMRenderTests", dependencies: ["OMMCore", "OMMRender"], swiftSettings: v5),
    ]
)
