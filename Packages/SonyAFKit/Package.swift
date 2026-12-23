// swift-tools-version: 5.10
import PackageDescription

var products: [Product] = [.library(name: "SonyAFKit", targets: ["SonyAFKit"]), .library(name: "SmartCull", targets: ["SmartCull"])]
var targets: [Target] = [.target(name: "SonyAFKit"), .target(name: "SmartCull", dependencies: ["SonyAFKit"]), .testTarget(name: "SonyAFKitTests", dependencies: ["SonyAFKit"]), .testTarget(name: "SmartCullTests", dependencies: ["SmartCull", "SonyAFKit"])]
#if os(macOS)
products.append(.library(name: "SonyAFVision", targets: ["SonyAFVision"]))
products.append(.executable(name: "sonyaf-validate", targets: ["SonyAFValidate"]))
targets.append(.target(name: "SonyAFVision", dependencies: ["SonyAFKit"]))
targets.append(.executableTarget(name: "SonyAFValidate", dependencies: ["SonyAFKit", "SonyAFVision"]))
#endif
let package = Package(name: "SonyAFKit", platforms: [.macOS(.v14)], products: products, targets: targets)
