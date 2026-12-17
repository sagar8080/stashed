// swift-tools-version: 6.0
import PackageDescription

// The cloud engines, kept apart so only this package can reach a model outside the Mac.
// Only approved categorization payloads and scrubbed conversation context leave the Mac.
let package = Package(
    name: "FinanceCloud",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "FinanceCloud", targets: ["FinanceCloud"])],
    dependencies: [
        .package(path: "../FinanceIntelligence"),
        // Pinned to an exact release: this code sees everything that leaves the Mac,
        // so an update is a reviewed change, never an automatic one.
        .package(url: "https://github.com/anthropics/ClaudeForFoundationModels.git", exact: "0.2.3"),
    ],
    targets: [
        .target(name: "FinanceCloud", dependencies: [
            "FinanceIntelligence",
            .product(name: "ClaudeForFoundationModels", package: "ClaudeForFoundationModels"),
        ]),
        .testTarget(name: "FinanceCloudTests", dependencies: ["FinanceCloud", "FinanceIntelligence"]),
    ]
)
