// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FinanceServices",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "FinanceServices", targets: ["FinanceServices"])],
    dependencies: [.package(path: "../FinanceCore"), .package(path: "../FinanceStorage")],
    targets: [
        .target(name: "FinanceServices", dependencies: ["FinanceCore", "FinanceStorage"]),
        .testTarget(name: "FinanceServicesTests", dependencies: ["FinanceServices"])
    ]
)
