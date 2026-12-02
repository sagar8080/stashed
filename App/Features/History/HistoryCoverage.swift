import FinanceCore
import SwiftUI

struct HistoryCoverage: View {
    let months: [HistoryMonth]
    let selected: Date
    let select: (Date) -> Void
    private let calendar = Calendar.current
    private let posting = OverviewStyle.accent
    private let balance = Color(red: 0.48, green: 0.55, blue: 0.62)

    private struct MonthColumn: Hashable, Comparable {
        let number: Int
        var isLeap = false
        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.number == rhs.number ? !lhs.isLeap && rhs.isLeap : lhs.number < rhs.number
        }
    }

    private func column(_ date: Date) -> MonthColumn {
        let parts = calendar.dateComponents([.month, .isLeapMonth], from: date)
        return MonthColumn(number: parts.month ?? 1, isLeap: parts.isLeapMonth == true)
    }

    var body: some View {
        let byYear = Dictionary(grouping: months) { calendar.component(.year, from: $0.date) }
        let observed = months.filter { $0.postedCount > 0 }.count
        let columns = Set((1...12).map { MonthColumn(number: $0) }).union(months.map { column($0.date) }).sorted()
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text("Record coverage").font(.headline)
                Spacer()
                Text("\(observed) of \(months.count) months with postings").font(.caption).foregroundStyle(OverviewStyle.muted)
            }
            HStack(spacing: 4) {
                Color.clear.frame(width: 36, height: 1)
                ForEach(columns, id: \.self) { column in
                    Text(header(column.number) + (column.isLeap ? "⁺" : "")).font(.caption2).foregroundStyle(OverviewStyle.muted)
                        .frame(maxWidth: .infinity).accessibilityHidden(true)
                }
            }
            ForEach(byYear.keys.sorted(), id: \.self) { year in
                let row = Dictionary(uniqueKeysWithValues: (byYear[year] ?? []).map { (column($0.date), $0) })
                HStack(spacing: 4) {
                    Text(String(year)).font(.caption).monospacedDigit().frame(width: 36, alignment: .leading)
                    ForEach(columns, id: \.self) { column in
                        if let item = row[column] {
                            Button { select(item.date) } label: {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(color(item)).frame(maxWidth: .infinity).frame(height: 19)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 3).strokeBorder(item.date == selected ? OverviewStyle.ink : OverviewStyle.rule,
                                            lineWidth: item.date == selected ? 2 : (item.postedCount + item.balanceAccountCount == 0 ? 1 : 0))
                                    }
                            }.buttonStyle(.plain).help(item.date.formatted(.dateTime.month(.wide).year()) + " · " + status(item))
                                .accessibilityLabel(item.date.formatted(.dateTime.month(.wide).year()) + ", " + status(item))
                                .accessibilityAddTraits(item.date == selected ? .isSelected : [])
                        } else { Color.clear.frame(maxWidth: .infinity).frame(height: 19).accessibilityHidden(true) }
                    }
                }
            }
            HStack(spacing: 15) {
                legend("Postings", posting)
                legend("Balance only", balance)
                legend("No records", OverviewStyle.paper)
            }
            Text("A month with records can still be missing accounts or part of a statement. Select a month to inspect its entries.")
                .font(.caption).foregroundStyle(OverviewStyle.muted)
        }.padding(.top, 4).accessibilityElement(children: .contain).accessibilityIdentifier("history-coverage")
    }

    private func header(_ number: Int) -> String {
        let names = calendar.veryShortStandaloneMonthSymbols
        return names.indices.contains(number - 1) ? names[number - 1] : String(number)
    }
    private func status(_ month: HistoryMonth) -> String {
        if month.postedCount > 0 { return "\(month.postedCount) posted entries" }
        return month.balanceAccountCount > 0 ? "Balance reports only" : "No records"
    }
    private func color(_ month: HistoryMonth) -> Color {
        if month.postedCount > 0 { return posting }
        return month.balanceAccountCount > 0 ? balance : OverviewStyle.paper
    }
    private func legend(_ label: String, _ fill: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(fill).frame(width: 10, height: 10)
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(OverviewStyle.rule, lineWidth: 0.7) }
            Text(label).font(.caption).foregroundStyle(OverviewStyle.muted)
        }
    }
}

struct HistorySpendingChanges: View {
    let state: AppState
    let current: HistoryMonth
    let prior: HistoryMonth?
    let accountID: String?

    private struct Change: Identifiable {
        let key: String, name: String, amount: Decimal, evidence: Date
        var id: String { key }
    }

    private func changes(previous: HistoryMonth) -> [Change] {
        let latest = Dictionary(uniqueKeysWithValues: current.categories.map { (SpendingCategory.key($0.category), $0) })
        let before = Dictionary(uniqueKeysWithValues: previous.categories.map { (SpendingCategory.key($0.category), $0) })
        return Set(latest.keys).union(before.keys).compactMap { key in
            guard let item = latest[key] ?? before[key] else { return nil }
            let change = (latest[key]?.amount ?? 0) - (before[key]?.amount ?? 0)
            guard change != 0 else { return nil }
            return Change(key: key, name: item.category, amount: change, evidence: latest[key] == nil ? previous.date : current.date)
        }.sorted { abs($0.amount) == abs($1.amount) ? $0.key < $1.key : abs($0.amount) > abs($1.amount) }
    }

    var body: some View {
        Divider()
        if let prior, prior.postedCount > 0 && current.postedCount > 0 {
            let ranked = changes(previous: prior)
            OverviewCaption(title: "Largest spending changes from " + prior.date.formatted(.dateTime.month(.abbreviated).year()))
            if ranked.isEmpty { Text("Recorded category spending was unchanged.").font(.callout).foregroundStyle(OverviewStyle.muted) }
            ForEach(Array(ranked.prefix(4))) { change in
                Button { state.openLedger(accountID: accountID, category: change.name, month: change.evidence) } label: {
                    HStack(spacing: 12) {
                        Text(change.name)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        GeometryReader { geometry in
                            let half = geometry.size.width / 2
                            let scale = abs(ranked.first?.amount ?? change.amount)
                            let width = half * CGFloat(amountValue(abs(change.amount) / scale))
                            ZStack(alignment: .leading) {
                                Rectangle().fill(OverviewStyle.rule).frame(width: 1, height: 13).offset(x: half)
                                Capsule().fill(change.amount > 0 ? OverviewStyle.accent : OverviewStyle.green)
                                    .frame(width: max(1, width), height: 5)
                                    .offset(x: change.amount > 0 ? half : half - width)
                            }.frame(maxHeight: .infinity)
                        }.frame(maxWidth: 190).frame(height: 18).accessibilityHidden(true)
                        Text(money(abs(change.amount), state.currency, cents: true) + (change.amount > 0 ? " more" : " less"))
                            .monospacedDigit().frame(minWidth: 105, alignment: .trailing)
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(OverviewStyle.muted)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("Open \(change.name) entries in " + change.evidence.formatted(.dateTime.month(.wide).year()))
            }
        } else {
            Text("A spending comparison needs posted entries in this month and the preceding calendar month.")
                .font(.caption).foregroundStyle(OverviewStyle.muted)
        }
    }
}
