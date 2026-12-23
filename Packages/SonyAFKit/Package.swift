// swift-tools-version: 5.10
import PackageDescription

var products: [Product] = [.library(name: "SonyAFKit", targets: ["SonyAFKit"])]
var targets: [Target] = [.target(name: "SonyAFKit"), .testTarget(name: "SonyAFKitTests", dependencies: ["SonyAFKit"])]
#if os(macOS)
products.append(.library(name: "SonyAFVision", targets: ["SonyAFVision"]))
targets.append(.target(name: "SonyAFVision", dependencies: ["SonyAFKit"]))
#endif
let package = Package(name: "SonyAFKit", platforms: [.macOS(.v14)], products: products, targets: targets)
