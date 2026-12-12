// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LunaCore",
    platforms: [.macOS(.v14), .iOS("26.0")],
    products: [.library(name: "LunaCore", targets: ["LunaCore"])],
    dependencies: [.package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20")],
    targets: [
        .target(name: "LunaCore", dependencies: ["ZIPFoundation"], path: "Core"),
        .testTarget(name: "LunaTests", dependencies: ["LunaCore"], path: "Tests")
    ]
)
