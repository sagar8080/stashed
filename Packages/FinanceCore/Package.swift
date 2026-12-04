// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FinanceCore",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "FinanceCore", targets: ["FinanceCore"])],
    targets: [
        .target(name: "FinanceCore"),
        .testTarget(name: "FinanceCoreTests", dependencies: ["FinanceCore"])
    ]
)
