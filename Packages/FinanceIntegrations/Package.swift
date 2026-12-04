// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FinanceIntegrations",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "FinanceIntegrations", targets: ["FinanceIntegrations"])],
    dependencies: [.package(path: "../FinanceCore")],
    targets: [
        .target(name: "FinanceIntegrations", dependencies: ["FinanceCore"]),
        .testTarget(name: "FinanceIntegrationsTests", dependencies: ["FinanceIntegrations"], resources: [.copy("Fixtures")])
    ]
)
