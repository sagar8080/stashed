import SwiftUI
import Charts
import FinanceCore
import FinanceIntelligence

/// One question on a workbook page, with its answer and the working behind it.
struct WorkbookEntryView: View {
    let state: AppState
    let entry: Workbook.Entry
    let page: UUID
    let isBusy: Bool
    let askAgain: () -> Void
    @State private var shown = 6

    /// The widest a line of prose runs.
    static let measure: CGFloat = 720

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.x4) {
                Text(entry.question).font(.role(.heading)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Menu {
                    if case .claude = entry.answer {
                        Button("Ask Again", action: askAgain).disabled(isBusy)
                    }
                    Button("Copy Answer") { SensitivePasteboard.copy(copyText) }
                    Divider()
                    Button("Delete", role: .destructive) { state.removeWorkbookEntry(entry.id, from: page) }
                } label: { Label("Answer actions", systemImage: "ellipsis.circle") }
                .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().accessibilityLabel("Answer actions")
            }
            Caption(meta).fixedSize(horizontal: false, vertical: true)
            switch entry.answer {
            case .search(let question, _): search(question)
            case .claude(let answer): claude(answer)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbook-entry")
    }

    private var meta: String {
        let day = entry.asked.formatted(.dateTime.month(.abbreviated).day().year())
        switch entry.answer {
        case .search(_, nil):
            return "Searched for the words you typed on \(day). Worked out from your ledger as it is now."
        case .search(_, let engine?):
            return "Read by \(engine.name), \(day). Worked out from your ledger as it is now."
        case .claude:
            return "Answered by Claude on \(day) at \(entry.asked.formatted(date: .omitted, time: .shortened)), with figures from your ledger at that time."
        }
    }

    private var copyText: String {
        switch entry.answer {
        case .search(let question, _): state.answer(question).sentence
        case .claude(let answer): answer.text
        }
    }

    // MARK: A search, worked out from the ledger now

    private func search(_ question: LedgerQuestion) -> some View {
        let answer = state.answer(question)
        let name = groupName(question.grouping)
        return VStack(alignment: .leading, spacing: Space.x4) {
            chips(question)
            Text(answer.sentence).font(.role(.bodyStrong)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: Self.measure, alignment: .leading)
                .accessibilityIdentifier("ask-answer")
            if question.grouping == .month, answer.groups.count > 1 {
                WorkbookBars(bars: answer.groups.reversed().enumerated().map { WorkbookBars.Bar(id: $0.offset, label: $0.element.name, amount: $0.element.total) },
                             tint: question.intent == .income ? .gain : .accent)
            }
            if !answer.groups.isEmpty {
                let amount = amountName(question)
                let signed = question.intent == .count || question.intent == .list
                let groups = question.grouping == .month ? Array(answer.groups.reversed()) : answer.groups
                WorkbookTable(columns: [name, "Transactions", amount],
                              rows: groups.map { [.init($0.name), .init($0.count.formatted(), numeric: true), figure($0.total, signed: signed)] },
                              total: [.init("Total"), .init(answer.rows.count.formatted(), numeric: true), figure(answer.total, signed: signed)])
            }
            if !answer.rows.isEmpty { transactions(answer.rows) }
        }
    }

    private func figure(_ value: Decimal, signed: Bool) -> WorkbookTable.Cell {
        signed ? .init(signedMoney(value, state.currency, cents: true), numeric: true, tint: Color.amount(value))
            : .init(money(value, state.currency, cents: true), numeric: true)
    }

    private func groupName(_ grouping: LedgerQuestion.Grouping) -> String {
        switch grouping {
        case .month: "Month"
        case .category: "Category"
        case .merchant: "Merchant"
        case .none: ""
        }
    }

    private func amountName(_ question: LedgerQuestion) -> String {
        switch question.intent {
        case .spending: "Spent"
        case .income: "Received"
        case .largest: question.ranksMoneyIn ? "Received" : "Spent"
        case .count, .list: "Net"
        }
    }

    private func transactions(_ rows: [LedgerTransaction]) -> some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Caption(rows.count == 1 ? "The transaction" : "The \(rows.count.formatted()) transactions")
            VStack(spacing: 0) {
                ForEach(rows.prefix(shown).map { (AppState.rowKey($0), $0) }, id: \.0) { _, row in
                    WorkbookTransactionRow(state: state, row: row)
                    Rule()
                }
            }
            .frame(maxWidth: Self.measure, alignment: .leading)
            if rows.count > shown {
                Button("Show \(min(50, rows.count - shown)) more") { shown += 50 }
                    .buttonStyle(.plain).foregroundStyle(.accent)
            }
        }
    }

    /// How the question was read, as chips. Each can be changed or removed; the answer follows at once.
    private func chips(_ question: LedgerQuestion) -> some View {
        let set: (LedgerQuestion) -> Void = { state.updateWorkbookSearch(entry.id, on: page, to: $0) }
        let accounts = Dictionary(state.snapshot.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return ChipFlow {
            Menu(intentName(question.intent)) {
                ForEach(LedgerQuestion.Intent.allCases, id: \.self) { intent in
                    Button(intentName(intent)) { var next = question; next.intent = intent; set(next) }
                }
            }.fixedSize().accessibilityIdentifier("ask-intent")
            ForEach(question.categories, id: \.self) { name in
                Chip(name) { var next = question; next.categories.removeAll { $0 == name }; set(next) }
            }
            ForEach(question.merchantWords, id: \.self) { word in
                Chip("“\(word)”") { var next = question; next.merchantWords.removeAll { $0 == word }; set(next) }
            }
            ForEach(question.accountIDs, id: \.self) { id in
                Chip(accounts[id] ?? "Account") { var next = question; next.accountIDs.removeAll { $0 == id }; set(next) }
            }
            if let start = question.start {
                Chip("From \(day(start))") { var next = question; next.start = nil; set(next) }
            }
            if let end = question.end, let last = Calendar.current.date(byAdding: .day, value: -1, to: end) {
                Chip("Through \(day(last))") { var next = question; next.end = nil; set(next) }
            }
            if let minimum = question.minimum {
                Chip("At least \(money(minimum, state.currency, cents: true))") { var next = question; next.minimum = nil; set(next) }
            }
            if let maximum = question.maximum {
                Chip("At most \(money(maximum, state.currency, cents: true))") { var next = question; next.maximum = nil; set(next) }
            }
            Menu(question.grouping == .none ? "No breakdown" : "By \(question.grouping.rawValue)") {
                ForEach(LedgerQuestion.Grouping.allCases, id: \.self) { grouping in
                    Button(grouping == .none ? "No breakdown" : "By \(grouping.rawValue)") { var next = question; next.grouping = grouping; set(next) }
                }
            }.fixedSize()
            Menu("Add category") {
                ForEach(state.categoryNames.filter { !question.categories.contains($0) }, id: \.self) { name in
                    Button(name) { var next = question; next.categories.append(name); set(next) }
                }
            }.fixedSize()
        }
        .accessibilityElement(children: .contain).accessibilityLabel("How Stashed read the question")
    }

    private func intentName(_ intent: LedgerQuestion.Intent) -> String {
        switch intent {
        case .spending: "Spending"
        case .income: "Money in"
        case .count: "How many"
        case .list: "Transactions"
        case .largest: "Largest"
        }
    }

    private func day(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day().year()) }

    // MARK: Claude's answer, kept as it was

    private func claude(_ answer: Workbook.ClaudeAnswer) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            if !answer.text.isEmpty {
                Text(answer.text).font(.role(.body)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: Self.measure, alignment: .leading)
                    .accessibilityIdentifier("ask-answer")
            }
            if answer.removedFigure {
                Text("Stashed left out a sentence with a figure it couldn’t check against your ledger.")
                    .font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let problem = answer.problem {
                HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
                    Text(problem).font(.role(.body)).foregroundStyle(.attention).fixedSize(horizontal: false, vertical: true)
                    Button("Ask Again", action: askAgain).disabled(isBusy)
                }
            }
            ForEach(Array(answer.tables.enumerated()), id: \.offset) { _, table in
                VStack(alignment: .leading, spacing: Space.x2) {
                    Caption(table.title)
                    if table.isMonthly, table.rows.count > 1 {
                        WorkbookBars(bars: table.rows.enumerated().compactMap { index, row in
                            guard case .text(let label) = row.first, row.count > 1, case .money(let amount) = row[1] else { return nil }
                            return WorkbookBars.Bar(id: index, label: label, amount: amount)
                        }, tint: table.risingIsGood ? .gain : .accent)
                    }
                    WorkbookTable(columns: table.columns, rows: table.rows.map { $0.map { cell($0, table, answer.currency) } },
                                  total: table.total.map { $0.map { cell($0, table, answer.currency) } })
                }
                .accessibilityIdentifier("workbook-working")
            }
            if !answer.steps.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: Space.x3) {
                        ForEach(Array(answer.steps.enumerated()), id: \.offset) { _, step in
                            VStack(alignment: .leading, spacing: Space.x1) {
                                Caption(step.title)
                                Text(step.sent).font(.role(.code)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(Space.x2)
                                    .background(.well, in: RoundedRectangle(cornerRadius: Radius.element))
                            }
                        }
                    }
                    .padding(.top, Space.x2)
                } label: {
                    Text(answer.steps.count == 1 ? "What was sent to Claude: 1 message" : "What was sent to Claude: \(answer.steps.count) messages")
                        .font(.role(.caption)).foregroundStyle(.textSecondary)
                }
                .frame(maxWidth: Self.measure, alignment: .leading)
            }
        }
    }

    private func cell(_ cell: AssistantTable.Cell, _ table: AssistantTable, _ currency: String) -> WorkbookTable.Cell {
        switch cell {
        case .text(let text): .init(text)
        case .money(let value): .init(money(value, currency, cents: true), numeric: true)
        case .change(let value): .init(signedMoney(value, currency, cents: true), numeric: true,
                                       tint: Color.change(value, risingIsGood: table.risingIsGood))
        case .count(let value): .init(value.formatted(), numeric: true)
        case .percent(let value): .init(value.formatted() + "%", numeric: true)
        }
    }
}

/// Rows of figures, the way a workbook lays them out: a head, aligned columns, numbers on the
/// right and a total in bold at the foot.
struct WorkbookTable: View {
    struct Cell {
        let text: String
        var numeric = false
        var tint: Color = .text
        init(_ text: String, numeric: Bool = false, tint: Color = .text) {
            self.text = text
            self.numeric = numeric
            self.tint = tint
        }
    }

    let columns: [String]
    let rows: [[Cell]]
    var total: [Cell]?

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: Space.x8, verticalSpacing: Space.x2) {
            GridRow {
                ForEach(columns.indices, id: \.self) { index in
                    Caption(columns[index]).gridColumnAlignment(isNumeric(index) ? .trailing : .leading)
                }
            }
            Rule().gridCellUnsizedAxes(.horizontal)
            ForEach(rows.indices, id: \.self) { index in
                GridRow {
                    ForEach(rows[index].indices, id: \.self) { column in
                        text(rows[index][column], strong: false)
                    }
                }
            }
            if let total {
                Rule().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    ForEach(total.indices, id: \.self) { column in text(total[column], strong: true) }
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: WorkbookEntryView.measure, alignment: .leading)
    }

    private func isNumeric(_ column: Int) -> Bool {
        (rows.first ?? total ?? []).indices.contains(column) && (rows.first ?? total ?? [])[column].numeric
    }

    private func text(_ cell: Cell, strong: Bool) -> some View {
        Text(cell.text)
            .font(.role(cell.numeric ? (strong ? .amountStrong : .amount) : (strong ? .bodyStrong : .body)))
            .foregroundStyle(cell.tint).lineLimit(1)
    }
}

/// Months as bars on a shared zero baseline. The table beside them carries every figure, so
/// the chart is hidden from VoiceOver.
struct WorkbookBars: View {
    struct Bar: Identifiable {
        let id: Int
        let label: String
        let amount: Decimal
    }

    let bars: [Bar]
    let tint: Color

    var body: some View {
        Chart(bars) { bar in
            BarMark(x: .value("Month", short(bar.label)), y: .value("Amount", amountValue(bar.amount)), width: .ratio(0.6))
                .foregroundStyle(tint)
        }
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel { if let label = value.as(String.self) { Text(label).font(.role(.caption)) } }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color.rule)
                AxisValueLabel { if let n = value.as(Double.self) { Text(n.formatted(.number.notation(.compactName))).font(.role(.caption)) } }
            }
        }
        .frame(maxWidth: WorkbookEntryView.measure).frame(height: 140)
        .accessibilityHidden(true)
    }

    /// "November 2026" as "Nov 26".
    private func short(_ label: String) -> String {
        let parts = label.split(separator: " ")
        guard parts.count == 2, parts[1].count == 4 else { return label }
        return "\(parts[0].prefix(3)) \(parts[1].suffix(2))"
    }
}

/// A transaction behind an answer. The whole row opens it in Transactions.
private struct WorkbookTransactionRow: View {
    let state: AppState
    let row: LedgerTransaction

    var body: some View {
        Button { state.openLedger(transaction: row) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
                Text(row.date.formatted(.dateTime.month(.abbreviated).day().year())).font(.role(.caption))
                    .foregroundStyle(.textSecondary).monospacedDigit().frame(width: 88, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(MerchantName.display(row.merchant)).font(.role(.body)).lineLimit(1)
                    Text(row.category).font(.role(.caption)).foregroundStyle(.textSecondary).lineLimit(1)
                }
                Spacer(minLength: Space.x2)
                Text(signedMoney(row.amount, state.currency, cents: true)).font(.role(.amount))
                    .foregroundStyle(Color.amount(row.amount, category: row.category))
                RowDisclosure()
            }
            .padding(.vertical, Space.x2).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Open in Transactions")
    }
}

/// One part of how a question was read, with a button that removes it.
private struct Chip: View {
    let title: String
    let remove: () -> Void
    init(_ title: String, remove: @escaping () -> Void) { self.title = title; self.remove = remove }

    var body: some View {
        HStack(spacing: Space.x1) {
            Text(title).font(.role(.body)).lineLimit(1)
            Button(action: remove) { Image(systemName: "xmark").imageScale(.small) }
                .buttonStyle(.borderless).accessibilityLabel("Remove \(title)")
        }
        .padding(.horizontal, Space.x2).padding(.vertical, Space.x1)
        .background(.well, in: Capsule())
    }
}

/// Lays chips out in rows, wrapping to the next row when one is full.
private struct ChipFlow: Layout {
    var spacing: CGFloat = Space.x2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            for (index, x) in row.items {
                subviews[index].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: .unspecified)
            }
        }
    }

    private struct Row { var items: [(Int, CGFloat)] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows = [Row()]
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if rows[rows.count - 1].width > 0, rows[rows.count - 1].width + spacing + size.width > width {
                let last = rows[rows.count - 1]
                rows.append(Row(y: last.y + last.height + spacing))
            }
            let x = rows[rows.count - 1].width == 0 ? 0 : rows[rows.count - 1].width + spacing
            rows[rows.count - 1].items.append((index, x))
            rows[rows.count - 1].width = x + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}
