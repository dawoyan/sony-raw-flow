// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "SonyAFKit", platforms: [.macOS(.v14)], products: [.library(name: "SonyAFKit", targets: ["SonyAFKit"])], targets: [.target(name: "SonyAFKit"), .testTarget(name: "SonyAFKitTests", dependencies: ["SonyAFKit"])])
