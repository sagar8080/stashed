import FinanceCore
import SwiftUI

/// The month's spending as a picture: how it built up against last month, and what it went on.
/// Choosing a category narrows the ledger below to it.
struct SpendingShapeSection: View {
    let state: AppState
    @Binding var category: String?
    @State private var expanded = false

    private struct Shape: Sendable {
        let pace: SpendingPace
        let summary: MonthSummary
    }

    var body: some View {
        MonthlyReport(state: state, input: 0) { analytics, month, through, _ in
            Shape(pace: analytics.spendingPace(month: month, through: through),
                  summary: analytics.month(containing: month, through: through))
        } content: { shape in
            chart(pace: shape.pace, summary: shape.summary)
        }
    }

    @ViewBuilder private func chart(pace: SpendingPace, summary: MonthSummary) -> some View {
        let spending = summary.spending
        if pace.spent > 0 || !spending.isEmpty {
            HStack(alignment: .top, spacing: Space.x8) {
                VStack(alignment: .leading, spacing: Space.x2) {
                    Text(message(pace)).font(.role(.bodyStrong)).fixedSize(horizontal: false, vertical: true)
                    PaceChart(pace: pace, currency: state.currency)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("ledger-pace")
                VStack(alignment: .leading, spacing: Space.x2) {
                    Text(lead(spending)).font(.role(.bodyStrong)).fixedSize(horizontal: false, vertical: true)
                    ShareBar(segments: segments(spending), currency: state.currency, selected: category, columns: 2) { name in
                        if name == "Everything else", !expanded, spending.count > 7 { expanded = true; return }
                        category = category == name ? nil : name
                    }
                    if summary.excessRefunds > 0 {
                        Caption("Shares exclude " + money(summary.excessRefunds, state.currency) + " in refunds beyond purchases. Net spending includes them.")
                    }
                    if expanded && spending.count > 7 {
                        Button("Show fewer categories") { expanded = false }.buttonStyle(TextLink())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("ledger-shares")
            }
        }
    }

    private func message(_ pace: SpendingPace) -> String {
        let month = state.selectionDate.formatted(.dateTime.month(.wide))
        var text = money(pace.spent, state.currency) + " spent in " + month
        if let before = pace.previousAtSameDay, before > 0 {
            let gap = pace.spent - before
            let size = money(abs(gap), state.currency)
            let earlier = (Calendar.current.date(byAdding: .month, value: -1, to: pace.month) ?? pace.month).formatted(.dateTime.month(.wide))
            let when = pace.isPartial ? " by this day." : "."
            text += abs(gap) < max(1, before / 50) ? ", level with " + earlier + when : ", " + size + (gap > 0 ? " more" : " less") + " than " + earlier + when
        } else { text += "." }
        return text
    }

    private func lead(_ spending: [CategoryTotal]) -> String {
        guard let top = spending.first else { return "No spending recorded." }
        let total = spending.reduce(Decimal.zero) { $0 + $1.amount }
        let share = total > 0 ? (top.amount / total).formatted(.percent.precision(.fractionLength(0))) : ""
        return top.category + " took " + share + " of spending."
    }

    private func segments(_ spending: [CategoryTotal]) -> [ShareSegment] {
        let shown = spending.prefix(expanded ? spending.count : 7)
        var result = shown.map { ShareSegment(name: $0.category, amount: $0.amount, color: .category($0.category)) }
        let rest = spending.dropFirst(shown.count).reduce(Decimal.zero) { $0 + $1.amount }
        if rest > 0 { result.append(ShareSegment(name: "Everything else", amount: rest, color: .dataNeutral)) }
        return result
    }
}

/// Patterns over several months, drawn: each category against its own usual level, the days of the week
/// money goes out on, and the merchants that took the most.
struct SpendingPatternsSection: View {
    let state: AppState
    @State private var showAllTrends = false
    @State private var narrow = false

    private struct Patterns: Sendable {
        let trends: [CategoryTrend]
        let merchants: [MerchantTotal]
        let weekdays: [WeekdaySpending]
    }

    var body: some View {
        MonthlyReport(state: state, input: 0) { analytics, month, through, _ in
            let trends = analytics.categoryTrends(ending: month, months: 6, through: through)
            try Task.checkCancellation()
            return Patterns(trends: trends, merchants: analytics.topMerchants(month: month, through: through, limit: 7),
                            weekdays: analytics.weekdaySpending(ending: month, months: 3, through: through))
        } content: { result in
            charts(trends: result.trends, merchants: result.merchants, weekdays: result.weekdays)
        }
    }

    @ViewBuilder private func charts(trends: [CategoryTrend], merchants: [MerchantTotal], weekdays: [WeekdaySpending]) -> some View {
        if !trends.isEmpty {
            VStack(alignment: .leading, spacing: Space.x6) {
                VStack(alignment: .leading, spacing: Space.x3) {
                    SectionHeader("Six months by category", detail: trendMessage(trends)) {
                        if trends.count > 8 {
                            Button(showAllTrends ? "Show fewer" : "Show all \(trends.count)") { showAllTrends.toggle() }
                                .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent)
                        }
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.x3), count: narrow ? 2 : 4), spacing: Space.x3) {
                        ForEach(showAllTrends ? trends : Array(trends.prefix(8))) { trend in
                            TrendTile(trend: trend, currency: state.currency) {
                                state.openLedger(category: trend.category, month: state.selectionDate, flow: .spending)
                            }
                        }
                    }
                    .onGeometryChange(for: Bool.self) { $0.size.width < 760 } action: { narrow = $0 }
                    HStack(spacing: Space.x4) {
                        ChartKey("A month, the latest at full strength") { RoundedRectangle(cornerRadius: 2).fill(Color.dataNeutral).frame(width: 8, height: 12) }
                        ChartKey("Usual level, the average of the earlier months") {
                            HStack(spacing: Space.x1) { ForEach(0..<3, id: \.self) { _ in Rectangle().fill(Color.textSecondary).frame(width: 3, height: 1) } }
                        }
                    }.accessibilityHidden(true)
                }
                .accessibilityIdentifier("insight-trends")
                HStack(alignment: .top, spacing: PS.gap) {
                    if !merchants.isEmpty {
                        VStack(alignment: .leading, spacing: Space.x3) {
                            SectionHeader("Where it went", detail: merchantMessage(merchants))
                            RankBars(items: merchants.map {
                                RankItem(name: $0.merchant, amount: $0.amount, color: .category($0.category),
                                         detail: $0.count == 1 ? $0.category : $0.category + ", \($0.count) entries", symbolCategory: $0.category)
                            }, currency: state.currency, labelWidth: 170) { item in
                                state.openLedger(merchant: item.name, month: state.selectionDate, flow: .spending)
                            }
                        }
                        .pulseCard()
                        .accessibilityIdentifier("insight-merchants")
                    }
                    if weekdays.contains(where: { $0.average != 0 }) {
                        VStack(alignment: .leading, spacing: Space.x3) {
                            SectionHeader("Days money goes out", detail: weekdayMessage(weekdays))
                            WeekdayColumns(days: weekdays, currency: state.currency, height: 170)
                        }
                        .pulseCard()
                        .accessibilityIdentifier("insight-weekdays")
                    }
                }
            }
        }
    }

    private func trendMessage(_ trends: [CategoryTrend]) -> String {
        guard let mover = trends.filter({ $0.hasUsual }).max(by: { abs($0.change) < abs($1.change) }), abs(mover.change) >= 1 else {
            return "Each category beside its own usual level."
        }
        return mover.category + " moved most, " + money(abs(mover.change), state.currency) + (mover.change > 0 ? " above" : " below") + " its usual month."
    }

    private func merchantMessage(_ merchants: [MerchantTotal]) -> String {
        guard let top = merchants.first else { return "" }
        return top.merchant + " took the most this month."
    }

    private func weekdayMessage(_ days: [WeekdaySpending]) -> String {
        guard let top = days.max(by: { $0.average < $1.average }), top.average > 0 else { return "" }
        let names = Calendar.current.weekdaySymbols
        let name = names.indices.contains(top.weekday - 1) ? names[top.weekday - 1] : "One day"
        return name + "s cost the most over three months, about " + money(top.average, state.currency) + " each."
    }
}
