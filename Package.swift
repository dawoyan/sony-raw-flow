// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "RawFlow",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "RawFlow", targets: ["RawFlowApp"]),
        .executable(name: "rawflow-look", targets: ["RawLookCLI"]),
        .library(name: "Core", targets: ["Core"]),
        .library(name: "Catalog", targets: ["Catalog"]),
        .library(name: "Imaging", targets: ["Imaging"]),
        .library(name: "Analysis", targets: ["Analysis"]),
        .library(name: "ImportKit", targets: ["ImportKit"]),
        .library(name: "ExportKit", targets: ["ExportKit"]),
        .library(name: "RawFlowUI", targets: ["RawFlowUI"])
    ],
    dependencies: [.package(path: "Packages/SonyAFKit")],
    targets: [
        .target(name: "Core"),
        .target(name: "Catalog", dependencies: ["Core"]),
        .target(name: "Imaging", dependencies: ["Core"]),
        .target(name: "Analysis", dependencies: ["Core", "Imaging"]),
        .target(name: "ImportKit", dependencies: ["Core", "Catalog"]),
        .target(name: "ExportKit", dependencies: ["Core", "Catalog", "Imaging"]),
        .target(name: "RawFlowUI", dependencies: ["Core", "Catalog", "Imaging", "Analysis", "ImportKit", "ExportKit", .product(name: "SonyAFKit", package: "SonyAFKit"), .product(name: "SonyAFVision", package: "SonyAFKit"), .product(name: "SmartCull", package: "SonyAFKit")]),
        .executableTarget(name: "RawFlowApp", dependencies: ["RawFlowUI", "Catalog"]),
        .executableTarget(name: "RawLookCLI", dependencies: ["Core", "Imaging"]),
        .testTarget(name: "CoreTests", dependencies: ["Core", "Catalog", "ImportKit", "Imaging", "ExportKit", "Analysis", "RawFlowUI"])
    ]
)
