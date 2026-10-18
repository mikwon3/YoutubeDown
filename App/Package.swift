// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "YTDown",
    platforms: [.macOS("15.0")],
    targets: [.executableTarget(name: "YTDown", path: "Sources/YTDown")]
)
