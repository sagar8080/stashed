import FinanceCore
import FinanceIntelligence
import SwiftUI

/// The month a review is open for.
struct ReviewedMonth: Identifiable, Equatable {
    let date: Date
    var id: Date { date }
}

/// A finished month in five cards: what came and went, where it went, what moved, who was paid, and where it left you.
/// Each figure is the same one Overview shows for that month.
struct MonthInReview: View {
    let state: AppState
    let recap: MonthlyRecap
    @State var index = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var currency: String { recap.currency }
    private var month: String { recap.month.start.formatted(.dateTime.month(.wide)) }
    private var before: String {
        (Calendar.current.date(byAdding: .month, value: -1, to: recap.month.start) ?? recap.month.start).formatted(.dateTime.month(.wide))
    }
    private static let names = ["In and out", "Where it went", "What moved", "Who was paid", "Where it left you"]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x5) {
            HStack(spacing: Space.x3) {
                Text(recap.month.start.formatted(.dateTime.month(.wide).year())).font(.role(.heading)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: Metrics.minimumTarget, height: Metrics.minimumTarget) }
                    .buttonStyle(.pressable).keyboardShortcut(.cancelAction).accessibilityLabel("Close").accessibilityIdentifier("month-review-close")
            }
            marks
            Group {
                switch index {
                case 0: flow
                case 1: spending
                case 2: moved
                case 3: merchants
                default: standing
                }
            }
            .frame(maxWidth: .infinity, minHeight: 330, maxHeight: 330, alignment: .topLeading)
            .id(index).transition(.opacity)
            HStack {
                Button { turn(-1) } label: { Label("Back", systemImage: "chevron.left") }
                    .disabled(index == 0).keyboardShortcut(.leftArrow, modifiers: []).accessibilityIdentifier("month-review-back")
                Spacer()
                Button("Open the month") { dismiss(); state.showOverview(month: recap.month.start) }.buttonStyle(TextLink())
                Spacer()
                Button(index == Self.names.count - 1 ? "Done" : "Next") { index == Self.names.count - 1 ? dismiss() : turn(1) }
                    .buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction).accessibilityIdentifier("month-review-next")
            }
            // The right arrow turns the page too, as the left one does.
            .background { Button("") { turn(1) }.keyboardShortcut(.rightArrow, modifiers: []).opacity(0).accessibilityHidden(true) }
        }
        .padding(Space.x6).frame(width: 654)
        .foregroundStyle(PS.ink).tint(PS.accent).buttonStyle(QuietButton()).background(PS.panel)
        .onChange(of: state.isLocked) { dismiss() }
        .onChange(of: state.workspaceHidden) { if state.workspaceHidden { dismiss() } }
        .accessibilityElement(children: .contain).accessibilityIdentifier("month-review")
    }

    private func turn(_ step: Int) {
        guard Self.names.indices.contains(index + step) else { return }
        withMotion(.disclosure, reduceMotion: reduceMotion) { index += step }
        AccessibilityNotification.Announcement(Self.names[index]).post()
    }

    /// Five marks, one filled for each card reached. They are buttons too.
    private var marks: some View {
        HStack(spacing: Space.x1) {
            ForEach(Self.names.indices, id: \.self) { place in
                Button { withMotion(.disclosure, reduceMotion: reduceMotion) { index = place } } label: {
                    Capsule().fill(place <= index ? Color.accent : PS.rule).frame(height: 4).padding(.vertical, Space.x2).contentShape(Rectangle())
                }.buttonStyle(.pressable).accessibilityLabel(Self.names[place]).accessibilityAddTraits(place == index ? .isSelected : [])
            }
        }
    }

    private func card(_ title: String, _ message: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(title).font(.role(.body)).foregroundStyle(Color.textSecondary)
                Text(message).font(.role(.title)).fixedSize(horizontal: false, vertical: true)
            }.accessibilityElement(children: .combine)
            content()
        }
    }

    // MARK: 1. In and out

    private var flow: some View {
        let most = max(recap.income, recap.spent, 1)
        let message = recap.income <= 0 ? money(recap.spent, currency) + " went out"
            : recap.saved >= 0 ? "You kept " + money(recap.saved, currency) : money(-recap.saved, currency) + " more went out than came in"
        return card(Self.names[0], message) {
            VStack(alignment: .leading, spacing: Space.x5) {
                bar("Came in", recap.income, most, .gain)
                bar("Went out", recap.spent, most, .accent)
                HStack(alignment: .top, spacing: Space.x10) {
                    if let rate = recap.savingsRate {
                        fact("Kept", (rate * 100 as Decimal).formatted(.number.precision(.fractionLength(0))) + "% of income")
                    }
                    if let previous = recap.previousSpent {
                        VStack(alignment: .leading, spacing: Space.x1) {
                            Caption("Spending")
                            ChangeLabel(Change(amount: recap.spent - previous, fraction: previous > 0 ? (recap.spent - previous) / previous : nil,
                                               period: "vs " + before, currency: currency, risingIsGood: false))
                        }
                    }
                }.padding(.top, Space.x2)
            }
        }
    }

    private func bar(_ name: String, _ amount: Decimal, _ most: Decimal, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack { Text(name); Spacer(); Text(money(amount, currency)).font(.role(.amountStrong)) }.font(.role(.body))
            GeometryReader { box in
                RoundedRectangle(cornerRadius: Radius.element, style: .continuous).fill(color)
                    .frame(width: max(2, box.size.width * amountValue(max(0, amount) / most))).growsIn()
            }.frame(height: 34).accessibilityHidden(true)
        }.accessibilityElement(children: .combine)
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: Space.x1) { Caption(label); Text(value).font(.role(.amountStrong)) }
            .accessibilityElement(children: .combine)
    }

    // MARK: 2. Where it went

    private var spending: some View {
        var items = recap.categories.filter { $0.amount > 0 }
            .map { RankItem(name: $0.category, amount: $0.amount, color: .category($0.category), symbolCategory: $0.category) }
        if recap.otherCategories > 0 { items.append(RankItem(name: "Everything else", amount: recap.otherCategories, color: .dataNeutral)) }
        let message = recap.categories.first.map { $0.category + " took the most, " + money($0.amount, currency) } ?? "Nothing was spent"
        return card(Self.names[1], message) {
            VStack(alignment: .leading, spacing: Space.x4) {
                RankBars(items: items, currency: currency, labelWidth: 190)
                if recap.refundsBeyondSpending > 0 {
                    Caption(money(recap.refundsBeyondSpending, currency) + " came back in refunds, so the month’s spending is " + money(recap.spent, currency) + ".")
                }
            }
        }
    }

    // MARK: 3. What moved

    private var moved: some View {
        let message = recap.changes.first.map { $0.category + " was " + (($0.change > 0 ? "up " : "down ") + money(abs($0.change), currency)) }
            ?? (recap.previousSpent == nil ? "There is no " + before + " to compare with" : "Every category matched " + before)
        return card(Self.names[2], message) {
            if !recap.changes.isEmpty {
                DivergingBars(items: recap.changes.map { Divergence(name: $0.category, change: $0.change) }, basis: before, currency: currency, labelWidth: 190)
            }
        }
    }

    // MARK: 4. Who was paid

    private var merchants: some View {
        let message = recap.merchants.first.map { "Most went to " + $0.merchant } ?? "No one was paid"
        return card(Self.names[3], message) {
            VStack(spacing: 0) {
                Rule()
                ForEach(recap.merchants) { line in
                    HStack(spacing: Space.x3) {
                        MerchantMark(name: line.merchant, category: line.category)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(line.merchant).font(.role(.bodyStrong)).lineLimit(1)
                            Caption(AppState.count(line.purchases, "payment"))
                        }
                        Spacer(minLength: Space.x2)
                        Text(money(line.amount, currency, cents: true)).font(.role(.amountStrong))
                    }.padding(.vertical, Space.x3).accessibilityElement(children: .combine)
                    Rule()
                }
                if let largest = recap.largestPurchase {
                    HStack {
                        Text("Largest single payment").foregroundStyle(Color.textSecondary)
                        Spacer()
                        Text(MerchantName.display(largest.merchant) + ", " + money(-largest.amount, currency, cents: true))
                    }.font(.role(.body)).padding(.top, Space.x4).accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: 5. Where it left you

    private var standing: some View {
        let message: String
        if let worth = recap.netWorth {
            let move = worth.end - worth.start
            message = move == 0 ? "Net worth stayed level" : "Net worth " + (move > 0 ? "rose " : "fell ") + money(abs(move), currency)
        } else { message = "Net worth needs every balance" }
        return card(Self.names[4], message) {
            VStack(alignment: .leading, spacing: Space.x5) {
                if let worth = recap.netWorth {
                    HStack(alignment: .lastTextBaseline, spacing: Space.x4) {
                        figure("Start of " + month, worth.start)
                        Image(systemName: "arrow.right").foregroundStyle(Color.textSecondary).accessibilityHidden(true)
                        figure("End of " + month, worth.end)
                    }
                    ChangeLabel(Change(amount: worth.end - worth.start, fraction: worth.start > 0 ? (worth.end - worth.start) / worth.start : nil,
                                       period: "in " + month, currency: currency))
                } else {
                    Text("At least one account had no balance at the start or the end of " + month + ".")
                        .font(.role(.body)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if recap.fees > 0 {
                    Rule()
                    HStack {
                        CategoryIcon(category: "Fees", size: 28)
                        Text("Fees and interest").font(.role(.bodyStrong))
                        Spacer()
                        Text(money(recap.fees, currency, cents: true)).font(.role(.amountStrong))
                    }.accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func figure(_ label: String, _ amount: Decimal) -> some View {
        VStack(alignment: .leading, spacing: Space.x1) { Caption(label); MoneyFigure(money(amount, currency), .figureLead) }
            .accessibilityElement(children: .combine)
    }
}

/// Last month's review waiting on Home for the first week of a new one.
struct MonthReviewCard: View {
    let recap: MonthlyRecap
    let open: () -> Void

    var body: some View {
        HStack(spacing: Space.x5) {
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(recap.month.start.formatted(.dateTime.month(.wide)) + " in review").font(PS.heading).accessibilityAddTraits(.isHeader)
                Text(recap.income > 0 && recap.saved >= 0 ? "You kept " + money(recap.saved, recap.currency) + " of " + money(recap.income, recap.currency)
                     : money(recap.spent, recap.currency) + " went out").font(.role(.body)).foregroundStyle(Color.textSecondary)
            }
            Spacer(minLength: Space.x2)
            Button("Look back", action: open).buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("open-month-review")
        }.reportSurface().accessibilityElement(children: .contain).accessibilityIdentifier("home-recap")
    }
}
