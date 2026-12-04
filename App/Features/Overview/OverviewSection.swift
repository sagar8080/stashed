import Foundation

enum OverviewSection: Hashable {
    case top, flow, balance, ledger
}

struct OverviewJump: Equatable {
    var section: OverviewSection
    var id = UUID()
}
