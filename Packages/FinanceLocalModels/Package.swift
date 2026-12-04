// swift-tools-version: 6.0
import PackageDescription

// What the app and the sealed model helper share: the pinned model catalog, the rules for which
// files a model may hold, and the helper's interface. No model code runs here, so the app itself
// never links MLX.
let package = Package(
    name: "FinanceLocalModels",
    platforms: [.macOS("27.0")],
    products: [.library(name: "FinanceLocalModels", targets: ["FinanceLocalModels"])],
    targets: [
        .target(name: "FinanceLocalModels"),
        .testTarget(name: "FinanceLocalModelsTests", dependencies: ["FinanceLocalModels"]),
    ]
)
