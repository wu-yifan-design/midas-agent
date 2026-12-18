// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Midas",
    platforms: [.macOS(.v14)], // ScreenCaptureKit screenshots need macOS 14
    targets: [
        .executableTarget(name: "Midas", path: "Sources/Midas")
    ]
)
