import SwiftUI
import WidgetKit

/// Safe to spend and the next bills, while the app is unlocked and the person asked for them. It reads one small
/// file and has no other access: no network and no way to the ledger.
struct FiguresWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: DeskShelf.widget, provider: FiguresProvider()) { FiguresView(figures: $0.figures) }
            .configurationDisplayName("Safe to spend")
            .description("What you can spend before payday and the next bills. Shown while Stashed is unlocked, once you turn it on in Settings.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct FiguresEntry: TimelineEntry {
    let date: Date
    let figures: DeskFigures?
}

private struct FiguresProvider: TimelineProvider {
    func placeholder(in context: Context) -> FiguresEntry { FiguresEntry(date: .now, figures: nil) }
    /// The gallery shows the hidden state: a preview with figures would be the person's own.
    func getSnapshot(in context: Context, completion: @escaping (FiguresEntry) -> Void) {
        completion(FiguresEntry(date: .now, figures: context.isPreview ? nil : DeskShelf.shared.read()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<FiguresEntry>) -> Void) {
        guard let figures = DeskShelf.shared.read() else {
            completion(Timeline(entries: [FiguresEntry(date: .now, figures: nil)], policy: .never))
            return
        }
        // They leave the desktop when they expire, even if nothing asks for a redraw. Asking again removes the file.
        completion(Timeline(entries: [FiguresEntry(date: .now, figures: figures), FiguresEntry(date: figures.expires, figures: nil)], policy: .after(figures.expires)))
    }
}

struct FiguresView: View {
    let figures: DeskFigures?
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let figures { shown(figures).privacySensitive() } else { hidden }
        }
        .foregroundStyle(Color.text)
        .containerBackground(for: .widget) { Color.canvas }
        .widgetURL(URL(string: "stashed://open/pulse"))
    }

    private var hidden: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Image(systemName: "lock").font(.role(.heading)).foregroundStyle(Color.accent)
            Spacer(minLength: 0)
            Text("Safe to spend").font(.role(.bodyStrong))
            Text("Shows while Stashed is unlocked").font(.role(.caption)).foregroundStyle(Color.textSecondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func shown(_ figures: DeskFigures) -> some View {
        HStack(alignment: .top, spacing: Space.x5) {
            VStack(alignment: .leading, spacing: Space.x1) {
                Text("Safe to spend").font(.role(.caption)).foregroundStyle(Color.textSecondary).lineLimit(1)
                Text(amount(figures)).font(.role(.figureLead)).minimumScaleFactor(0.5).lineLimit(1)
                    .foregroundStyle((figures.safe ?? 0) < 0 ? Color.loss : Color.text)
                Text("until " + figures.until.formatted(.dateTime.month(.abbreviated).day())).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                if let account = figures.account { Text(account).font(.role(.caption)).foregroundStyle(Color.textSecondary).lineLimit(1) }
                Spacer(minLength: 0)
                DayStrip(figures: figures).frame(height: 14)
            }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
            if family == .systemMedium { bills(figures) }
        }
    }

    private func bills(_ figures: DeskFigures) -> some View {
        Link(destination: URL(string: "stashed://open/bills")!) {
            VStack(alignment: .leading, spacing: Space.x2) {
                if figures.bills.isEmpty { Text("No bills coming up").font(.role(.caption)).foregroundStyle(Color.textSecondary) }
                ForEach(figures.bills) { bill in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(bill.name).font(.role(.bodyStrong)).lineLimit(1)
                        HStack(spacing: Space.x2) {
                            Text(bill.date.formatted(.dateTime.month(.abbreviated).day()))
                            Spacer(minLength: 0)
                            Text("~" + money(bill.amount, figures.currency)).monospacedDigit().foregroundStyle(Color.text)
                        }.font(.role(.caption)).foregroundStyle(Color.textSecondary).lineLimit(1)
                    }.accessibilityElement(children: .combine)
                }
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func amount(_ figures: DeskFigures) -> String {
        guard let safe = figures.safe else { return "No estimate" }
        return (figures.isEstimate ? "~" : "") + money(safe, figures.currency)
    }

    private func money(_ amount: Decimal, _ currency: String) -> String {
        (amount < 0 ? "−" : "") + abs(amount).formatted(.currency(code: currency))
    }
}

/// The days until payday, one mark each. A tall mark is a day with a bill.
private struct DayStrip: View {
    let figures: DeskFigures

    var body: some View {
        let calendar = Calendar.current
        let days = min(31, max(1, calendar.dateComponents([.day], from: figures.from, to: figures.until).day ?? 1))
        let due = Set(figures.bills.compactMap { calendar.dateComponents([.day], from: figures.from, to: calendar.startOfDay(for: $0.date)).day })
        HStack(alignment: .bottom, spacing: Space.half) {
            ForEach(0..<days, id: \.self) { day in
                Capsule().fill(due.contains(day) ? Color.accent : Color.dataContext).frame(maxWidth: 6).frame(height: due.contains(day) ? 14 : 5)
            }
        }.accessibilityHidden(true)
    }
}
