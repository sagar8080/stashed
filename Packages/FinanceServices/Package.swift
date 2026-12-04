// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FinanceServices",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "FinanceServices", targets: ["FinanceServices"])],
    dependencies: [.package(path: "../FinanceCore"), .package(path: "../FinanceStorage")],
    targets: [
        .target(name: "FinanceServices", dependencies: ["FinanceCore", "FinanceStorage"]),
        .testTarget(name: "FinanceServicesTests", dependencies: ["FinanceServices"])
    ]
)
