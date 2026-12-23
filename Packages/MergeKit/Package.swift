// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MergeKit",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MergeKit", targets: ["MergeKit"])],
    targets: [
        .target(name: "MergeKit"),
        .testTarget(name: "MergeKitTests", dependencies: ["MergeKit"])
    ]
)
