import FinanceCore
import SwiftUI

struct HistoryCoverage: View {
    let months: [HistoryMonth]
    let selected: Date
    let select: (Date) -> Void
    private let calendar = Calendar.current
    private let posting = Color.accent
    private let balance = Color.dataNeutral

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
        VStack(alignment: .leading, spacing: Space.x2) {
            Caption("\(observed) of \(months.count) months with postings")
            HStack(spacing: Space.x1) {
                Color.clear.frame(width: 36, height: 1)
                ForEach(columns, id: \.self) { column in
                    Text(header(column.number) + (column.isLeap ? "⁺" : "")).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        .frame(maxWidth: .infinity).accessibilityHidden(true)
                }
            }
            ForEach(byYear.keys.sorted(), id: \.self) { year in
                let row = Dictionary(uniqueKeysWithValues: (byYear[year] ?? []).map { (column($0.date), $0) })
                HStack(spacing: Space.x1) {
                    Text(String(year)).font(.role(.caption)).monospacedDigit().frame(width: 36, alignment: .leading)
                    ForEach(columns, id: \.self) { column in
                        if let item = row[column] {
                            Button { select(item.date) } label: {
                                RoundedRectangle(cornerRadius: Radius.inner)
                                    .fill(color(item)).frame(maxWidth: .infinity).frame(height: Metrics.minimumTarget)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: Radius.inner).strokeBorder(item.date == selected ? Color.text : Color.rule,
                                            lineWidth: item.date == selected ? 2 : (item.postedCount + item.balanceAccountCount == 0 ? 1 : 0))
                                        if item.postedCount == 0 && item.balanceAccountCount > 0 {
                                            Image(systemName: "minus").font(.role(.caption)).foregroundStyle(Color.canvas)
                                                .accessibilityHidden(true)
                                        }
                                    }
                            }.buttonStyle(.row).help(item.date.formatted(.dateTime.month(.wide).year()) + ", " + status(item))
                                .accessibilityLabel(item.date.formatted(.dateTime.month(.wide).year()) + ", " + status(item))
                                .accessibilityAddTraits(item.date == selected ? .isSelected : [])
                        } else { Color.clear.frame(maxWidth: .infinity).frame(height: Metrics.minimumTarget).accessibilityHidden(true) }
                    }
                }
            }
            HStack(spacing: Space.x4) {
                legend("Postings", posting)
                legend("Balance only", balance)
                legend("No records", Color.canvas)
            }
            Caption("A month with postings can still have missing days or accounts.")
        }.padding(.top, Space.x1).accessibilityElement(children: .contain).accessibilityIdentifier("history-coverage")
    }

    private func header(_ number: Int) -> String {
        let names = calendar.veryShortStandaloneMonthSymbols
        return names.indices.contains(number - 1) ? names[number - 1] : String(number)
    }
    private func status(_ month: HistoryMonth) -> String {
        if month.postedCount > 0 && month.postedCount == month.transferCount { return "Transfers only" }
        if month.postedCount > 0 && !month.hasCashActivity { return "Entries awaiting classification" }
        if month.postedCount > 0 { return "\(month.postedCount) posted entries" }
        return month.balanceAccountCount > 0 ? "Balance reports only" : "No records"
    }
    private func color(_ month: HistoryMonth) -> Color {
        if month.postedCount > 0 { return posting }
        return month.balanceAccountCount > 0 ? balance : Color.canvas
    }
    private func legend(_ label: String, _ fill: Color) -> some View {
        HStack(spacing: Space.x1) {
            RoundedRectangle(cornerRadius: 2).fill(fill).frame(width: 10, height: 10)
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(Color.rule, lineWidth: Metrics.hairline) }
            Text(label).font(.role(.caption)).foregroundStyle(Color.textSecondary)
        }
    }
}

struct HistorySpendingChanges: View {
    let state: AppState
    let current: HistoryMonth
    let prior: HistoryMonth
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
        VStack(alignment: .leading, spacing: Space.x2) {
            let ranked = changes(previous: prior)
            if ranked.isEmpty { Text("Recorded category spending was unchanged.").font(.role(.body)).foregroundStyle(Color.textSecondary) }
            ForEach(Array(ranked.prefix(4))) { change in
                Button { state.openLedger(accountID: accountID, category: change.name, month: change.evidence, flow: .spending) } label: {
                    HStack(spacing: Space.x3) {
                        CategoryLabel(category: change.name)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        GeometryReader { geometry in
                            let half = geometry.size.width / 2
                            let scale = abs(ranked.first?.amount ?? change.amount)
                            let width = half * CGFloat(amountValue(abs(change.amount) / scale))
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.rule).frame(width: 1, height: 13).offset(x: half)
                                // More spending is the bad direction: red to the right; less is green to the left.
                                Capsule().fill(Color.change(change.amount, risingIsGood: false))
                                    .frame(width: max(1, width), height: 5)
                                    .offset(x: change.amount > 0 ? half : half - width)
                            }.frame(maxHeight: .infinity)
                        }.frame(maxWidth: 190).frame(height: 18).accessibilityHidden(true)
                        Text(money(abs(change.amount), state.currency) + (change.amount > 0 ? " more" : " less"))
                            .font(.role(.amount)).foregroundStyle(Color.change(change.amount, risingIsGood: false))
                            .frame(minWidth: 105, alignment: .trailing)
                        RowDisclosure()
                    }.frame(minHeight: Metrics.minimumTarget).contentShape(Rectangle())
                }.buttonStyle(.row).help("Open \(change.name) entries in " + change.evidence.formatted(.dateTime.month(.wide).year()))
            }
        }
    }
}
