// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FinanceStorage",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [.library(name: "FinanceStorage", targets: ["FinanceStorage"])],
    dependencies: [
        .package(path: "../FinanceCore"),
        .package(url: "https://github.com/sqlcipher/GRDB.swift.git", exact: "7.12.0")
    ],
    targets: [
        .target(
            name: "FinanceStorage",
            dependencies: ["FinanceCore", .product(name: "GRDB", package: "GRDB.swift")],
            resources: [.copy("Notices")]
        ),
        .testTarget(name: "FinanceStorageTests", dependencies: ["FinanceStorage"], resources: [.copy("Fixtures")])
    ]
)
