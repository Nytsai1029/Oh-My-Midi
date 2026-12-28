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
            resources: [.copy("Shaders"), .copy("Grand")],
            swiftSettings: v5
        ),
        // Optimised even in debug builds: it must keep up with the audio thread.
        .target(name: "OMMSound", swiftSettings: v5 + [.unsafeFlags(["-O"])]),
        .executableTarget(
            name: "OhMyMidi",
            dependencies: ["OMMCore", "OMMRender", "OMMSound"],
            swiftSettings: v5
        ),
        // Renders the concert grand's pictures. Not part of the app.
        .executableTarget(name: "GrandBake", resources: [.copy("Trace.metal")], swiftSettings: v5),
        .testTarget(name: "OMMCoreTests", dependencies: ["OMMCore"], swiftSettings: v5),
        .testTarget(name: "OMMSoundTests", dependencies: ["OMMSound"], swiftSettings: v5),
        .testTarget(name: "OMMRenderTests", dependencies: ["OMMCore", "OMMRender"], swiftSettings: v5),
    ]
)
