// swift-tools-version:5.9
import PackageDescription

// The app target needs the macOS SDK. Tests depend only on MidasCore, so `swift test` can run
// where that SDK is absent. On a Mac, `swift build` still produces the Midas executable.
var targets: [Target] = [
    .target(name: "MidasCore", path: "Sources/MidasCore"),
    .testTarget(name: "MidasTests", dependencies: ["MidasCore"], path: "Tests/MidasTests"),
]
#if os(macOS)
targets.insert(
    .executableTarget(name: "Midas", dependencies: ["MidasCore"], path: "Sources/Midas"),
    at: 1
)
#endif

let package = Package(
    name: "Midas",
    platforms: [.macOS(.v14)], // ScreenCaptureKit screenshots need macOS 14
    targets: targets
)
