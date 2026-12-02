import SwiftUI

enum OverviewStyle {
    static let paper = Color.white
    static let ink = Color(red: 0.118, green: 0.130, blue: 0.155)
    static let muted = Color(red: 0.367, green: 0.390, blue: 0.430)
    static let rule = Color(red: 0.866, green: 0.874, blue: 0.893)
    static let accent = Color(red: 0.280, green: 0.329, blue: 0.650)
    static let sidebar = Color(red: 0.961, green: 0.965, blue: 0.973)
    static let selection = Color(red: 0.893, green: 0.903, blue: 0.931)
    static let subtle = Color(red: 0.975, green: 0.978, blue: 0.984)
    static let green = Color(red: 0.137, green: 0.426, blue: 0.344)

}

struct OverviewCaption: View {
    var title: String
    var body: some View {
        Text(title).font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(OverviewStyle.muted)
    }
}

enum OverviewSection: Hashable {
    case top, flow, balance, ledger
}

struct OverviewJump: Equatable {
    var section: OverviewSection
    var id = UUID()
}
