// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FinanceCore",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [.library(name: "FinanceCore", targets: ["FinanceCore"])],
    targets: [
        .target(name: "FinanceCore"),
        .testTarget(name: "FinanceCoreTests", dependencies: ["FinanceCore"])
    ]
)
