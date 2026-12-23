// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "SonyAFKit", platforms: [.macOS(.v14)], products: [.library(name: "SonyAFKit", targets: ["SonyAFKit"]), .library(name: "SonyAFVision", targets: ["SonyAFVision"])], targets: [.target(name: "SonyAFKit"), .target(name: "SonyAFVision", dependencies: ["SonyAFKit"]), .testTarget(name: "SonyAFKitTests", dependencies: ["SonyAFKit"])])
