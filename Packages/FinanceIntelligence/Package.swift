// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FinanceIntelligence",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "FinanceIntelligence", targets: ["FinanceIntelligence"])],
    dependencies: [.package(path: "../FinanceCore")],
    targets: [
        .target(name: "FinanceIntelligence", dependencies: ["FinanceCore"]),
        .testTarget(name: "FinanceIntelligenceTests", dependencies: ["FinanceIntelligence", "FinanceCore"])
    ]
)
