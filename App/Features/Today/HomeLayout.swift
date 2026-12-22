import SwiftUI

/// The parts of Home a person can move or put away. Safe to spend stays first: it is what Home is for.
enum HomeSection: String, Codable, CaseIterable, Identifiable, Sendable {
    case attention, budgets, next, worth, month, recent
    var id: Self { self }

    var name: String {
        switch self {
        case .attention: "Attention and bills"
        case .budgets: "Budgets"
        case .next: "Worth a look"
        case .worth: "Net worth"
        case .month: "This month in charts"
        case .recent: "The last 30 days"
        }
    }
    var symbol: String {
        switch self {
        case .attention: "bell"
        case .budgets: "slider.horizontal.3"
        case .next: "bookmark"
        case .worth: "chart.line.uptrend.xyaxis"
        case .month: "chart.bar"
        case .recent: "calendar"
        }
    }
}

/// The order of Home and what is hidden from it.
struct HomeLayout: WorkspaceFeature {
    static let key = "home-layout"
    private(set) var order = HomeSection.allCases
    var hidden: Set<HomeSection> = []

    init() {}
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // A section this version doesn't know is dropped, and one added since goes to the end.
        func sections(_ key: CodingKeys) throws -> [HomeSection] {
            (try values.decodeIfPresent([String].self, forKey: key) ?? []).compactMap(HomeSection.init(rawValue:))
        }
        var known: [HomeSection] = []
        for section in try sections(.order) + HomeSection.allCases where !known.contains(section) { known.append(section) }
        order = known
        hidden = Set(try sections(.hidden))
    }

    var shown: [HomeSection] { order.filter { !hidden.contains($0) } }

    mutating func move(_ section: HomeSection, by step: Int) {
        guard let from = order.firstIndex(of: section), order.indices.contains(from + step) else { return }
        order.swapAt(from, from + step)
    }
    mutating func move(from source: IndexSet, to target: Int) { order.move(fromOffsets: source, toOffset: target) }
}

/// Drag a row to move it, or use its arrows; untick it to put it away.
struct ArrangeHome: View {
    let state: AppState

    var body: some View {
        let layout = state.feature(HomeLayout.self)
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack {
                Text("Arrange Home").font(.role(.bodyStrong)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Reset") { state.updateFeature(HomeLayout.self) { $0 = HomeLayout() } }
                    .buttonStyle(TextLink()).disabled(layout == HomeLayout()).accessibilityIdentifier("arrange-reset")
            }
            List {
                ForEach(layout.order) { section in
                    HStack(spacing: Space.x2) {
                        Toggle(section.name, isOn: Binding(get: { !layout.hidden.contains(section) }, set: { on in
                            state.updateFeature(HomeLayout.self) { if on { $0.hidden.remove(section) } else { $0.hidden.insert(section) } }
                        })).toggleStyle(.checkbox).labelsHidden().accessibilityIdentifier("arrange-show-" + section.rawValue)
                        Image(systemName: section.symbol).foregroundStyle(Color.accent).frame(width: 20).accessibilityHidden(true)
                        Text(section.name).font(.role(.body)).lineLimit(1)
                            .foregroundStyle(layout.hidden.contains(section) ? Color.textSecondary : Color.text)
                        Spacer(minLength: Space.x1)
                        step(section, -1, "chevron.up", "up", enabled: layout.order.first != section)
                        step(section, 1, "chevron.down", "down", enabled: layout.order.last != section)
                    }
                    .listRowSeparator(.hidden).accessibilityElement(children: .contain)
                }
                .onMove { source, target in state.updateFeature(HomeLayout.self) { $0.move(from: source, to: target) } }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).scrollDisabled(true).frame(height: 216)
            .motion(.disclosure, value: layout.order)
        }
        .padding(Space.x4).frame(width: 340)
    }

    private func step(_ section: HomeSection, _ change: Int, _ symbol: String, _ word: String, enabled: Bool) -> some View {
        Button { state.updateFeature(HomeLayout.self) { $0.move(section, by: change) } } label: {
            Image(systemName: symbol).frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.pressable).foregroundStyle(Color.accent).disabled(!enabled).opacity(enabled ? 1 : 0.3)
            .accessibilityLabel("Move " + section.name + " " + word).accessibilityIdentifier("arrange-\(word)-" + section.rawValue)
    }
}
