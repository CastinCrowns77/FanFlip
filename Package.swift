// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "FanFlip",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "FanFlip", path: "Sources/FanFlip")]
)
