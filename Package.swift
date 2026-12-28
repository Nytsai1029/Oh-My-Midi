// swift-tools-version: 6.2
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "OhMyMidi",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "OMMCore", resources: [.copy("Languages")], swiftSettings: v5),
        // The model of the concert grand and its path tracer. Optimised even in debug builds, which would take minutes to build it.
        .target(name: "OMMGrand", swiftSettings: v5 + [.unsafeFlags(["-O"])]),
        .target(
            name: "OMMRender",
            dependencies: ["OMMCore", "OMMGrand"],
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
        // Makes the pictures of the concert grand that ship with the app.
        .executableTarget(name: "GrandBake", dependencies: ["OMMGrand"], swiftSettings: v5 + [.unsafeFlags(["-O"])]),
        .testTarget(name: "OMMCoreTests", dependencies: ["OMMCore"], swiftSettings: v5),
        .testTarget(name: "OMMSoundTests", dependencies: ["OMMSound"], swiftSettings: v5),
        .testTarget(name: "OMMRenderTests", dependencies: ["OMMCore", "OMMGrand", "OMMRender"], swiftSettings: v5),
    ]
)
