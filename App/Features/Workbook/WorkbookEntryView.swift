import SwiftUI
import Charts
import FinanceCore
import FinanceIntelligence
import FinanceCloud

/// One question on a workbook page, with its answer and the working behind it.
struct WorkbookEntryView: View {
    let state: AppState
    let entry: Workbook.Entry
    let page: UUID
    let privacy: HistoricalMerchantPrivacy
    let isBusy: Bool
    var evidenceInPanel = false
    let askAgain: () -> Void
    let askHere: () -> Void
    @State private var shown = 6
    @State private var width: CGFloat = 0
    @State private var showsFigures = false

    /// The widest a line of prose runs.
    static let measure: CGFloat = 720

    private var isPrivateSearch: Bool {
        guard case .search(let query, _) = entry.answer, !query.merchantWords.isEmpty else { return false }
        let terms = query.merchantWords.joined(separator: " ")
        return privacy.display(terms) != terms || privacy.display(entry.question) != entry.question
    }

    private var repeatQuestion: some View {
        let hidden = privacy.display(entry.question) != entry.question
        return Button("Ask Again", action: askAgain).disabled(isBusy || hidden)
            .help(hidden ? "This question mentions a private merchant. Write a new question to leave the name out." : "Ask this question again")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.x4) {
                Spacer(minLength: 0)
                Text(privacy.display(entry.question)).font(PS.text).textSelection(.enabled)
                    .padding(.horizontal, Space.x5).padding(.vertical, Space.x3)
                    .background(PS.tint, in: RoundedRectangle(cornerRadius: 20))
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Menu {
                    if case .claude = entry.answer { repeatQuestion }
                    Button("Copy Answer") { SensitivePasteboard.copy(privacy.display(copyText)) }.disabled(isPrivateSearch)
                    Divider()
                    Button("Delete", role: .destructive) { state.removeWorkbookEntry(entry.id, from: page) }
                } label: { Label("Answer actions", systemImage: "ellipsis.circle") }
                .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().accessibilityLabel("Answer actions")
            }
            Label("Stashed",systemImage:"sparkles").font(PS.strong).foregroundStyle(PS.accent)
            if case .search = entry.answer { Caption(meta).fixedSize(horizontal: false, vertical: true) }
            switch entry.answer {
            case .search where isPrivateSearch:
                // Replaying the old name against masked rows could falsely report zero spending.
                Text("This search used a private merchant name. Start a new search by category or date to include those transactions.")
                    .font(.role(.body)).fixedSize(horizontal: false, vertical: true)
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
        case .claude(let result):
            if result.problem != nil {
                return result.tables.isEmpty ? "Question from \(day)" : "Calculated on this Mac on \(day)"
            }
            return "\((result.engine ?? .claude).name)   /   Calculated \(day) at \(entry.asked.formatted(date: .omitted, time: .shortened))"
        }
    }

    private var copyText: String {
        switch entry.answer {
        case .search(let question, _): state.answer(question).sentence
        case .claude(let answer): ([answer.text] + answer.tables.compactMap { $0.recordedResult(currency: answer.currency) }).filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    // MARK: A search, worked out from the ledger now

    private func search(_ question: LedgerQuestion) -> some View {
        let answer = state.answer(question)
        return VStack(alignment: .leading, spacing: Space.x5) {
            VStack(alignment: .leading, spacing: Space.x2) {
                Caption("Read as")
                chips(question)
            }
            if width >= 900, !answer.rows.isEmpty {
                // On a wide window the finding and the transactions behind it sit side by side.
                HStack(alignment: .top, spacing: Space.x10) {
                    finding(question, answer).frame(maxWidth: Self.measure, alignment: .leading)
                    transactions(answer.rows).frame(minWidth: 320, maxWidth: 460, alignment: .leading)
                    Spacer(minLength: 0)
                }
            } else {
                finding(question, answer)
                if !answer.rows.isEmpty { transactions(answer.rows) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// The answer itself: the figure, the sentence, a chart of the breakdown, and the figures behind the chart.
    private func finding(_ question: LedgerQuestion, _ answer: LedgerAnswer) -> some View {
        let name = groupName(question.grouping)
        let amount = amountName(question)
        let signed = question.intent == .count || question.intent == .list
        let groups = question.grouping == .month ? Array(answer.groups.reversed()) : answer.groups
        let charted = answer.groups.count > 1
        let table = WorkbookTable(columns: [name, "Transactions", amount],
                                  rows: groups.map { [.init($0.name), .init($0.count.formatted(), numeric: true), figure($0.total, signed: signed)] },
                                  total: [.init("Total"), .init(answer.rows.count.formatted(), numeric: true), figure(answer.total, signed: signed)])
        return VStack(alignment: .leading, spacing: Space.x4) {
            if !answer.rows.isEmpty { lead(question, answer) }
            Text(privacy.display(answer.sentence)).font(.role(answer.rows.isEmpty ? .bodyStrong : .body)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: Self.measure, alignment: .leading)
                .accessibilityIdentifier("ask-answer")
            if charted {
                if question.grouping == .month {
                    WorkbookBars(bars: groups.enumerated().map { WorkbookBars.Bar(id: $0.offset, label: $0.element.name, amount: $0.element.total) },
                                 tint: question.intent == .income ? .gain : .accent, currency: state.currency)
                } else {
                    let byCategory = question.grouping == .category
                    // A bar is a length, so only totals above zero are drawn; the figures list every one.
                    let drawn = groups.filter { $0.total > 0 }.sorted { $0.total > $1.total }
                    RankBars(items: drawn.prefix(8).map { group in
                        RankItem(name: group.name, amount: group.total, color: byCategory ? Color.category(group.name) : .accent,
                                 detail: AppState.count(group.count, "transaction"), symbolCategory: byCategory ? group.name : nil)
                    }, currency: state.currency)
                    .frame(maxWidth: Self.measure, alignment: .leading)
                    if drawn.count != groups.count || groups.count > 8 {
                        Caption("The chart draws " + (drawn.count > 8 ? "the largest 8 of " : "") + "\(groups.count) groups"
                                + (drawn.count != groups.count ? ", leaving out those that net to zero or less" : "") + ". The figures list them all.")
                    }
                }
                DisclosureGroup(isExpanded: $showsFigures) { table.padding(.top, Space.x2) } label: {
                    Text("The figures").font(.role(.caption)).foregroundStyle(.textSecondary)
                }
                .frame(maxWidth: Self.measure, alignment: .leading)
            } else if !answer.groups.isEmpty {
                table
            }
        }
    }

    /// The one number the question asked for, set large.
    private func lead(_ question: LedgerQuestion, _ answer: LedgerAnswer) -> some View {
        let count = AppState.count(answer.rows.count, "transaction")
        let period = period(question)
        let detail = [count, period].compactMap { $0 }.joined(separator: ", ")
        return Group {
            switch question.intent {
            case .spending:
                Figure(label: "Spent", value: money(answer.total, state.currency, cents: true), detail: detail, lead: true)
            case .income:
                Figure(label: "Received", value: money(answer.total, state.currency, cents: true), detail: detail, lead: true, tint: .gain)
            case .count:
                Figure(label: "Transactions", value: answer.rows.count.formatted(), detail: period, lead: true)
            case .list:
                Figure(label: "Net", value: signedMoney(answer.total, state.currency, cents: true), detail: detail, lead: true, tint: Color.amount(answer.total))
            case .largest:
                Figure(label: "Largest", value: money(abs(answer.rows.first?.amount ?? 0), state.currency, cents: true),
                       detail: answer.rows.first.map { MerchantName.display($0.merchant) + ", " + day($0.date) }, lead: true)
            }
        }
    }

    /// "Nov 1, 2026 to Nov 30, 2026", when the question named dates.
    private func period(_ question: LedgerQuestion) -> String? {
        let last = question.end.flatMap { Calendar.current.date(byAdding: .day, value: -1, to: $0) }
        switch (question.start, last) {
        case let (start?, end?): return day(start) + " to " + day(end)
        case let (start?, nil): return "since " + day(start)
        case let (nil, end?): return "through " + day(end)
        default: return nil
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
                    .buttonStyle(.pressable).foregroundStyle(.accent)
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
            let visual = answer.tables.contains { $0.presentation(currency: answer.currency) != nil }
            if !visual { Caption(meta).fixedSize(horizontal: false, vertical: true) }
            ForEach(Array(answer.tables.enumerated()), id: \.offset) { _, table in
                VStack(alignment: .leading, spacing: Space.x3) {
                    Caption(privacy.display(table.title) + "   /   " + answer.currency)
                    if evidenceInPanel && table.presentation(currency: answer.currency) != nil {
                        EmptyView()
                    } else if let result = table.presentation(currency: answer.currency) {
                        AnswerVisual(state: state, result: result, columns: table.columns, currency: answer.currency,
                                     privacy: privacy, snapshot: answer.snapshot)
                    } else if table.isMonthly, table.rows.count > 1 {
                        WorkbookBars(bars: table.rows.enumerated().compactMap { index, row in
                            guard case .text(let label) = row.first, row.count > 1, case .money(let amount) = row[1] else { return nil }
                            return WorkbookBars.Bar(id: index, label: privacy.display(label), amount: amount)
                        }, tint: table.risingIsGood ? .gain : .accent, currency: answer.currency)
                    }
                    DisclosureGroup("View calculation") {
                        ScrollView(.horizontal) {
                            WorkbookTable(columns: table.columns.map(privacy.display), rows: table.rows.map { $0.map { cell($0, table, answer.currency) } },
                                          total: table.total.map { $0.map { cell($0, table, answer.currency) } })
                        }
                    }
                    .font(.role(.body)).accessibilityIdentifier("answer-calculation")
                }
                .accessibilityIdentifier("workbook-working")
            }
            if !answer.text.isEmpty {
                if visual && !evidenceInPanel && answer.engine?.isCloud != true {
                    DisclosureGroup("Explanation") { answerText(answer) }.font(.role(.body))
                } else { answerText(answer) }
            }
            if visual && state.answerSnapshot != answer.snapshot {
                HStack(spacing: Space.x3) {
                    Caption(meta + ". Recalculate before opening entries.")
                    Button("Recalculate", action: askAgain).disabled(isBusy || privacy.display(entry.question) != entry.question)
                }
            }
            if answer.removedFigure {
                Text("Stashed left out a sentence with a figure it couldn’t check against your ledger.")
                    .font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let problem = answer.problem {
                if !visual, answer.engine == .openAI, let table = answer.tables.last,
                   let line = table.recordedResult(currency: answer.currency) {
                    Text(privacy.display(line)).font(.role(.bodyStrong)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let storageFailure = answer.engine == .openAI &&
                    (problem == CloudMerchantError.keychain.localizedDescription ||
                     problem.hasPrefix("ChatGPT is paused because secure storage is unavailable"))
                Text(storageFailure ? CloudMerchantError.keychain.localizedDescription : privacy.display(problem))
                    .font(.role(.body)).foregroundStyle(.attention).fixedSize(horizontal: false, vertical: true)
                if storageFailure, let profile = state.activeChatGPT {
                    Button("Reconnect ChatGPT…") { state.connectChatGPT(profile, reconnect: true) }
                        .disabled(isBusy || state.chatGPTBusy)
                        .help("Sign in again in your browser. Your question won’t be resent.")
                }
                HStack(spacing: Space.x3) {
                    repeatQuestion
                    if answer.engine?.isCloud == true {
                        Button("Answer on This Mac", action: askHere)
                            .disabled(isBusy || privacy.display(entry.question) != entry.question)
                            .help("Start a local conversation with this question. No cloud request is made.")
                    }
                    if answer.engine == .openAI { PlanUsageLink() }
                }
            }
            if visual {
                DisclosureGroup("Sources") {
                    VStack(alignment: .leading, spacing: Space.x2) {
                        Caption(meta)
                        if let time = answer.bankUpdate { Caption("Most recent bank update " + time.formatted(date: .abbreviated, time: .shortened)) }
                        ForEach(Array(answer.tables.enumerated()), id: \.offset) { _, table in
                            if let context = table.context {
                                if let warning = state.bankWarning(currency: answer.currency, names: Set(context.sources.map(\.account))),
                                   context.months.isEmpty || context.months.contains(String(format: "%04d-%02d", Calendar.current.component(.year, from: state.reference), Calendar.current.component(.month, from: state.reference))) ||
                                   context.lastDates.contains(where: { Calendar.current.isDate($0, equalTo: state.reference, toGranularity: .month) }) {
                                    Caption(warning)
                                }
                                if answer.tables.count > 1 { Caption(privacy.display(table.title)) }
                                if context.kind == .balance { Caption("Latest reported balances, including signed debts.") }
                                else if context.kind == .recurring { Caption("Expected dates are estimates based on recorded charges.") }
                                else {
                                    Caption(context.measure == .income ? "Posted income only." :
                                            context.kind == .largest ? "Posted purchases before refunds." :
                                            "Posted spending, net of refunds. Transfers, hidden and unresolved entries excluded.")
                                }
                                ForEach(Array(context.sources.enumerated()), id: \.offset) { _, source in
                                    let gap = source.missing.isEmpty ? (context.months.isEmpty ? "" : "   /   Dates covered") :
                                        "   /   Unverified dates in " + source.missing.joined(separator: ", ")
                                    Text(privacy.display(source.account) + gap).font(.role(.caption))
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.font(.role(.body))
            }
            if !answer.steps.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: Space.x3) {
                        ForEach(Array(answer.steps.enumerated()), id: \.offset) { _, step in
                            VStack(alignment: .leading, spacing: Space.x1) {
                                Caption(privacy.display(step.title))
                                Text(privacy.display(step.sent)).font(.role(.code)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(Space.x2)
                                    .background(.well, in: RoundedRectangle(cornerRadius: Radius.element))
                            }
                        }
                    }
                    .padding(.top, Space.x2)
                } label: {
                    Text((answer.problem == nil ? "Shared with " : "Prepared for ") + (answer.engine ?? .claude).name + " (" + answer.steps.count.formatted() + ")")
                        .font(.role(.caption)).foregroundStyle(.textSecondary)
                }
                .frame(maxWidth: Self.measure, alignment: .leading)
            }
        }
    }

    private func answerText(_ answer: Workbook.ClaudeAnswer) -> some View {
        Text(privacy.display(answer.text)).font(PS.text).lineSpacing(Space.x1).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: Self.measure, alignment: .leading)
            .accessibilityIdentifier("ask-answer")
    }

    private func cell(_ cell: AssistantTable.Cell, _ table: AssistantTable, _ currency: String) -> WorkbookTable.Cell {
        switch cell {
        case .text(let text): .init(privacy.display(text))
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
    var currency = "USD"

    var body: some View {
        Chart(bars) { bar in
            BarMark(x: .value("Month", short(bar.label)), y: .value("Amount", amountValue(bar.amount)), width: .ratio(0.6))
                .foregroundStyle(tint).cornerRadius(Radius.inner)
                .annotation(position: .top, spacing: Space.x1) {
                    // The figure itself, never a rounded "4K": only an axis tick is abbreviated.
                    if bars.count <= 8 {
                        Text(money(bar.amount, currency))
                            .font(.role(.caption)).monospacedDigit().foregroundStyle(Color.textSecondary)
                    }
                }
        }
        .chartPlotStyle { $0.wipesIn(from: .bottom) }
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
        .frame(maxWidth: WorkbookEntryView.measure).frame(height: 180)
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
                VStack(alignment: .leading, spacing: Space.half) {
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
        .buttonStyle(.row).help("Open in Transactions")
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

/// Keep a checked result usable if the subsequent explanation fails. Use
/// only the calculation and scope already built by the local ledger tool.
extension AssistantTable {
    @MainActor func recordedResult(currency: String) -> String? {
        guard let cells = total ?? rows.first else { return nil }
        if cells.count == 4, case .money(let first) = cells[1], case .money(let last) = cells[2],
           case .change(let delta) = cells[3], columns.count == 4 {
            return "\(title)\n\(columns[1])  \(money(first, currency))    \(columns[2])  \(money(last, currency))    Change  \(signedMoney(delta, currency))"
        }
        if cells.count == 3, case .money(let amount) = cells[1], case .count(let count) = cells[2] {
            return "\(title)\n\(money(amount, currency)) across \(AppState.count(count, "transaction"))"
        }
        return nil
    }
}
