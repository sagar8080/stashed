import FinanceCore
import SwiftUI

struct HistoryCoverage: View {
    let months: [HistoryMonth]
    let accounts: [AccountCoverage]
    let names: [String: String]
    let selected: Date
    let select: (Date) -> Void
    private let calendar = Calendar.current
    private let posting = Color.accent
    private let partial = Color.accentWash
    private let balance = Color.dataNeutral

    private enum Share { case all, some, balance, none }

    /// Accounts that have opened by this month and still lack activity records make it partial.
    private func share(_ month: HistoryMonth) -> Share {
        let records = accounts.map { $0.record(in: month.date) }
        let active = records.filter(\.hasActivityRecord).count
        if active > 0 { return active == records.count ? .all : .some }
        return records.contains(.balanceOnly) ? .balance : .none
    }

    /// Accounts with a gap in the selected month come first.
    private var ordered: [AccountCoverage] {
        accounts.sorted {
            let a = $0.record(in: selected).hasActivityRecord, b = $1.record(in: selected).hasActivityRecord
            return a == b ? (names[$0.id] ?? "", $0.id) < (names[$1.id] ?? "", $1.id) : !a
        }
    }

    private func icon(_ record: AccountMonthRecord) -> String {
        switch record {
        case .entries(_, let whole): whole ? "checkmark.circle.fill" : "circle.lefthalf.filled"
        case .quiet: "checkmark.circle.fill"
        case .balanceOnly: "minus.circle"
        case .missing: "questionmark.circle"
        }
    }

    private func detail(_ record: AccountMonthRecord, account: AccountCoverage) -> String {
        switch record {
        case .entries(let count, let whole):
            return (count == 1 ? "1 entry" : "\(count.formatted()) entries") + (whole ? ", whole month" : "")
        case .quiet: return "Covered, no activity"
        case .balanceOnly: return "Balance only"
        case .missing: return account.start.map { selected < $0 } == true ? "Before first record" : "No records"
        }
    }

    /// The range's gaps after the account's first record, in words.
    private func gaps(_ account: AccountCoverage) -> String {
        guard let start = account.start else { return "No records" }
        let missing = months.filter { $0.date >= start && !account.record(in: $0.date).hasActivityRecord }.map(\.date)
        let first = "Records from " + start.formatted(.dateTime.month(.abbreviated).year())
        guard let earliest = missing.first else { return first + ", no gaps" }
        return first + ", " + (missing.count == 1 ? "no activity in " + earliest.formatted(.dateTime.month(.abbreviated).year())
                               : "\(missing.count) months without activity")
    }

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
        let complete = months.filter { share($0) == .all }.count
        let columns = Set((1...12).map { MonthColumn(number: $0) }).union(months.map { column($0.date) }).sorted()
        VStack(alignment: .leading, spacing: Space.x2) {
            Caption(accounts.count == 1 ? "\(complete) of \(months.count) months have activity records"
                    : "\(complete) of \(months.count) months have activity records for every account")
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
                                        if let mark = symbol(item) {
                                            Image(systemName: mark).font(.role(.caption))
                                                .foregroundStyle(share(item) == .some ? Color.text : Color.canvas)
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
                legend("Every account", posting)
                legend("Some accounts", partial)
                legend("Balance only", balance)
                legend("No records", Color.canvas)
            }
            Rule()
            let month = selected.formatted(.dateTime.month(.wide).year())
            Text("Accounts in " + month).font(.role(.bodyStrong))
            ForEach(ordered) { account in
                let record = account.record(in: selected)
                HStack(spacing: Space.x2) {
                    Image(systemName: icon(record)).foregroundStyle(record.hasActivityRecord ? Color.accent : Color.attention)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Space.half) {
                        Text(names[account.id] ?? "Account").lineLimit(1)
                        Caption(gaps(account))
                    }
                    Spacer(minLength: Space.x2)
                    Caption(detail(record, account: account))
                }.accessibilityElement(children: .combine).accessibilityIdentifier("history-coverage-account")
            }
            PulseNote("Entries alone don’t prove a full month", info: "An account with entries can still have missing days unless its statement covers the whole month.")
        }.padding(.top, Space.x1).accessibilityElement(children: .contain).accessibilityIdentifier("history-coverage")
    }

    private func header(_ number: Int) -> String {
        let names = calendar.veryShortStandaloneMonthSymbols
        return names.indices.contains(number - 1) ? names[number - 1] : String(number)
    }
    private func status(_ month: HistoryMonth) -> String {
        if month.postedCount > 0 && month.postedCount == month.transferCount { return "Transfers only" }
        if month.postedCount > 0 && !month.hasCashActivity { return "Entries awaiting classification" }
        if month.postedCount > 0 {
            let missing = accounts.count { !$0.record(in: month.date).hasActivityRecord }
            return (month.postedCount == 1 ? "1 posted entry" : "\(month.postedCount) posted entries") +
                (missing == 0 ? "" : ", " + AppState.count(missing, "account") + " without activity records")
        }
        return month.balanceAccountCount > 0 ? "Balance reports only" : "No records"
    }
    private func color(_ month: HistoryMonth) -> Color {
        switch share(month) {
        case .all: posting
        case .some: partial
        case .balance: balance
        case .none: Color.canvas
        }
    }
    private func symbol(_ month: HistoryMonth) -> String? {
        switch share(month) {
        case .some: "circle.lefthalf.filled"
        case .balance: "minus"
        case .all, .none: nil
        }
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
