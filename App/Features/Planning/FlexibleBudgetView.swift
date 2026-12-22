import FinanceCore
import SwiftUI

/// One number for the month: everything that isn't a bill or money moved between accounts. The month's spending is
/// always bills plus this, so the two parts are shown side by side and a category can be moved from one to the other.
struct FlexibleBudgetView: View {
    let state: AppState
    @State private var narrow = false
    /// The limit before it was changed in place, so one press puts it back.
    @State private var undo: Decimal?
    @State private var target: Side?

    private enum Side { case flexible, bills }
    private struct Input: Equatable, Sendable {
        /// Without its limit, which doesn't change what was spent.
        let rule: FlexibleRule
        let notBills: Set<String>
        let today: Date
    }
    private struct Report: Sendable {
        let month: FlexibleMonth
        let suggestion: FlexibleSuggestion?
        let wholeMonths: Int
    }

    private var currency: String { state.currency }
    private var limit: Decimal? { state.budgetBook.flexible(in: currency).limit }

    private func setLimit(_ amount: Decimal?) -> Bool {
        let before = limit
        let kept = state.updateFlexible { $0.limit = amount }
        if kept, undo == nil { undo = before }
        return kept
    }

    var body: some View {
        var rule = state.budgetBook.flexible(in: currency)
        let _ = rule.limit = nil
        MonthlyReport(state: state, input: Input(rule: rule, notBills: state.reviewDecisions.notBills, today: state.throughToday)) { analytics, month, through, input in
            Report(month: analytics.flexibleMonth(month, through: through, rule: input.rule, notBills: input.notBills),
                   suggestion: analytics.suggestedFlexible(asOf: input.today, rule: input.rule, notBills: input.notBills),
                   wholeMonths: analytics.recordedMonths(upTo: input.today, through: input.today).count - 1)
        } content: { report in
            VStack(alignment: .leading, spacing: PS.gap) {
                lead(report)
                VStack(alignment: .leading, spacing: Space.x4) {
                    PlanningHeading(title: "Flexible spending") { EmptyView() }
                    PaceChart(pace: report.month.pace, currency: currency, limit: limit ?? report.suggestion?.suggested,
                              limitName: limit == nil ? "Suggested" : "Limit", height: 230) { setLimit($0) }
                        .accessibilityIdentifier("flexible-pace")
                    if let projection = report.month.activity.projectedSpend {
                        PlanningDatum(label: "Month-end estimate", value: "~" + money(projection, currency))
                    }
                }.reportSurface()
                parts(report.month)
            }
            .onGeometryChange(for: Bool.self) { $0.size.width < 700 } action: { narrow = $0 }
        }
    }

    // MARK: What is left

    private func lead(_ report: Report) -> some View {
        let month = report.month.activity
        return VStack(alignment: .leading, spacing: Space.x4) {
            if let limit {
                let left = limit - month.spent, status = month.status(limit: limit)
                HStack(alignment: .lastTextBaseline) {
                    VStack(alignment: .leading, spacing: Space.x1) {
                        HStack(spacing: Space.half) {
                            Caption(left >= 0 ? "Left to spend" : "Over")
                            InfoSign("Everything you spend that isn’t a bill. Transfers, card payments and money moved to savings aren’t spending. Limits by category sit inside this number, so they are never added to it.", about: "one number")
                        }
                        HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                            MoneyFigure(planningAmount(abs(left), currency), .display).foregroundStyle(left >= 0 ? Color.text : Color.attention)
                            if left >= 0, !month.finished { Text(month.daysLeft == 0 ? "for today" : "for \(month.daysLeft + 1) days").foregroundStyle(Color.textSecondary) }
                        }.accessibilityElement(children: .combine).accessibilityIdentifier("flexible-left")
                    }
                    Spacer()
                    if let each = report.month.perDay(limit: limit, currency: currency) {
                        VStack(alignment: .trailing, spacing: Space.x1) {
                            Text(money(each, currency) + " a day").font(.role(.figure))
                            Caption("Today included")
                        }.accessibilityElement(children: .combine).accessibilityIdentifier("flexible-per-day")
                    }
                }
                Meter(fraction: amountValue(month.spent / limit), tint: status.tint, marker: month.finished ? nil : month.elapsedFraction)
                HStack(spacing: Space.x3) {
                    Text(planningAmount(month.spent, currency) + " spent").foregroundStyle(Color.textSecondary)
                    BudgetStatusLabel(status: status, currency: currency, month: month)
                    Spacer(minLength: 0)
                    if let undo, undo != limit {
                        Button("Undo") { if setLimit(undo) { self.undo = nil } }.controlSize(.small)
                            .accessibilityLabel("Undo, back to " + planningAmount(undo, currency)).accessibilityIdentifier("flexible-limit-undo")
                    }
                    AmountStepper(label: "Flexible limit", value: limit, currency: currency, step: 25, identifier: "flexible-limit") { setLimit($0) }
                    Menu { Button("Remove this number") { _ = setLimit(nil); undo = nil } } label: { Image(systemName: "ellipsis") }
                        .menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
                }
            } else {
                Caption("One number for everything that isn’t a bill")
                if let found = report.suggestion {
                    HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                        MoneyFigure(planningAmount(found.suggested, currency), .display)
                        Text("a month").foregroundStyle(Color.textSecondary)
                    }.accessibilityElement(children: .combine).accessibilityIdentifier("flexible-suggestion")
                    HStack(spacing: Space.half) {
                        Text("The middle of your last \(found.months.count) whole months was \(money(found.typical, currency)), rounded up.").foregroundStyle(Color.textSecondary)
                        InfoSign(found.months.map { $0.month.formatted(.dateTime.month(.abbreviated).year()) + "  " + money($0.spent, currency) }.joined(separator: "\n"), about: "these months")
                    }
                } else {
                    Text("Three whole months on record give you a figure to start from. You have \(report.wholeMonths).").foregroundStyle(Color.textSecondary)
                }
                HStack(spacing: Space.x3) {
                    if let found = report.suggestion {
                        Button("Start with " + money(found.suggested, currency)) { _ = setLimit(found.suggested) }
                            .buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("flexible-start")
                        Text("or your own").foregroundStyle(Color.textSecondary)
                    }
                    AmountStepper(label: "Flexible limit", value: report.suggestion?.suggested ?? 0, currency: currency, step: 25, identifier: "flexible-limit") { setLimit($0) }
                }
            }
        }.leadSurface()
    }

    // MARK: The two parts

    private func parts(_ month: FlexibleMonth) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            HStack(alignment: .firstTextBaseline) {
                PulseHeading("All spending in " + state.selectionDate.formatted(.dateTime.month(.wide)),
                             info: "Bills are the categories that are bills by nature, and any charge on a schedule. Drag a category across, or use its button, to count it the other way.")
                Text(planningAmount(month.total, currency)).font(.role(.amountStrong)).accessibilityIdentifier("flexible-total")
            }
            if month.activity.spent > 0, month.billsSpent > 0 {
                ShareBar(segments: [ShareSegment(name: "Flexible", amount: month.activity.spent, color: .accent),
                                    ShareSegment(name: "Bills", amount: month.billsSpent, color: .dataNeutral)], currency: currency, columns: 2)
            }
            let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.x6)) : AnyLayout(HStackLayout(alignment: .top, spacing: Space.x8))
            layout {
                column("Flexible", month.activity.spent, month.flexible, rows: month.activity.rows, side: .flexible)
                column("Bills", month.billsSpent, month.bills, rows: month.billRows, side: .bills)
            }
        }.reportSurface()
    }

    private func column(_ title: String, _ total: Decimal, _ items: [CategoryTotal], rows: [LedgerTransaction], side: Side) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.role(.bodyStrong))
                Spacer()
                Text(planningAmount(total, currency)).font(.role(.amountStrong))
            }.padding(.bottom, Space.x2).accessibilityElement(children: .combine).accessibilityIdentifier(side == .bills ? "flexible-bills" : "flexible-rest")
            Rule()
            if items.isEmpty { Caption("Nothing yet").padding(.vertical, Space.x3) }
            ForEach(items) { item in
                HStack(spacing: Space.x3) {
                    Button {
                        state.openLedger(selection: LedgerSelection(label: title + ", " + item.category, rows: rows.filter {
                            SpendingCategory.key(CashTotals.expenseName($0)) == SpendingCategory.key(item.category)
                        }), allTime: true)
                    } label: {
                        HStack(spacing: Space.x2) {
                            CategoryIcon(category: item.category)
                            Text(item.category).lineLimit(1)
                            Spacer(minLength: Space.x2)
                            Text(planningAmount(item.amount, currency)).font(.role(.amount))
                        }.contentShape(Rectangle())
                    }.buttonStyle(.row)
                    Button(side == .bills ? "Not a bill" : "Bill") { move(item.category, to: side == .bills ? .flexible : .bills) }
                        .controlSize(.small)
                        .accessibilityLabel(side == .bills ? "Count \(item.category) as flexible" : "Count \(item.category) as a bill")
                        .accessibilityIdentifier((side == .bills ? "flexible-free-" : "flexible-bill-") + SpendingCategory.key(item.category))
                }
                .padding(.vertical, Space.x2)
                .draggable(item.category) { CategoryLabel(category: item.category).padding(Space.x2) }
                Rule()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.x2)
        .background(target == side ? Color.accentWash : .clear, in: RoundedRectangle(cornerRadius: Radius.element))
        .dropDestination(for: String.self) { names, _ in
            guard let name = names.first, !items.contains(where: { $0.category == name }) else { return false }
            return move(name, to: side)
        } isTargeted: { target = $0 ? side : target == side ? nil : target }
    }

    @discardableResult private func move(_ category: String, to side: Side) -> Bool {
        state.updateFlexible { $0.count(category, asBills: side == .bills) }
    }
}
