// swift-tools-version: 5.10
import PackageDescription
var products: [Product] = [.library(name: "MergeKit", targets: ["MergeKit"])]
var targets: [Target] = [.target(name: "MergeKit"), .testTarget(name: "MergeKitTests", dependencies: ["MergeKit"])]
#if os(macOS)
products.append(.library(name: "MergeKitRAW", targets: ["MergeKitRAW"]))
targets.append(.target(name: "MergeKitRAW", dependencies: ["MergeKit"]))
targets.append(.testTarget(name: "MergeKitRAWTests", dependencies: ["MergeKitRAW"]))
#endif
let package = Package(name: "MergeKit", platforms: [.macOS(.v14)], products: products, targets: targets)
