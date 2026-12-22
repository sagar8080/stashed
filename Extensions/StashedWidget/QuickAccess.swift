import SwiftUI
import WidgetKit

@main
struct StashedWidgets: WidgetBundle {
    var body: some Widget {
        StashedWidget()
        FiguresWidget()
    }
}

// This one never reads the shared folder: no network, financial data or access to the ledger.
private struct QuickEntry: TimelineEntry { let date: Date }
private struct QuickProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickEntry { QuickEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (QuickEntry) -> Void) { completion(placeholder(in: context)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickEntry>) -> Void) {
        completion(Timeline(entries: [placeholder(in: context)], policy: .never))
    }
}

struct StashedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "StashedQuickAccess", provider: QuickProvider()) { _ in
            VStack(alignment: .leading, spacing: 12) {
                Label("Stashed", systemImage: "waveform.path.ecg").font(.headline)
                HStack(spacing: 8) {
                    action("Home", "house", "pulse")
                    action("Bills", "calendar", "bills")
                    action("Invest", "chart.line.uptrend.xyaxis", "portfolio")
                    action("Ask", "sparkles", "ask")
                }
            }.containerBackground(.background, for: .widget)
        }.configurationDisplayName("Stashed shortcuts")
            .description("Jump to your finances without showing balances on the desktop.")
            .supportedFamilies([.systemMedium])
    }
    private func action(_ title: String, _ icon: String, _ route: String) -> some View {
        Link(destination: URL(string: "stashed://open/" + route)!) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption)
            }.frame(maxWidth: .infinity).padding(.vertical, 8)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
