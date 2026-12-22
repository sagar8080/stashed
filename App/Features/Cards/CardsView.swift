import FinanceCore
import FinanceIntelligence
import SwiftUI

/// What the card report depends on besides the ledger.
private struct CardInput: Equatable, Sendable {
    let cards: [CardPreference]
    let credits: CardCreditBook
}

/// Which card to use for what, what the past year earned and missed, and whether each card is worth keeping.
struct CardsView: View {
    @Bindable var state: AppState
    @State private var editor: CardDraft?

    private var unlinked: [FinancialAccount] {
        let linked = Set(state.preferences.cards.compactMap(\.accountID))
        return state.snapshot.accounts.filter {
            $0.kind == .credit && $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame && !linked.contains($0.id)
        }.sorted { ($0.institution, $0.name, $0.id) < ($1.institution, $1.name, $1.id) }
    }

    var body: some View {
        let saved = planningCards(state), digits = currencyDigits(state.currency)
        MonthlyReport(state: state, input: CardInput(cards: saved, credits: state.feature()), currentMonth: true, keepsWhileUpdating: true) { analytics, _, through, input -> CardPlan in
            let rules = input.cards.map { ($0, $0.rule(analytics.placements)) }
            return CardPlan(analytics: analytics, cards: rules.map(\.1),
                            linked: Dictionary(rules.compactMap { card, rule in card.accountID.map { ($0, rule) } }, uniquingKeysWith: { first, _ in first }),
                            fees: Dictionary(input.cards.compactMap { card in card.program?.feeDue.map { (card.id.uuidString, $0) } }, uniquingKeysWith: { first, _ in first }),
                            credits: input.credits.credits(for: input.cards, rows: analytics.snapshot.transactions, through: through, digits: digits, calendar: analytics.calendar),
                            through: through, digits: digits)
        } content: { plan in
            VStack(alignment: .leading, spacing: PS.gap) {
                if !plan.reminders.isEmpty { reminders(plan).reportSurface() }
                if saved.isEmpty { start(plan).reportSurface() }
                if !unlinked.isEmpty { setup.reportSurface() }
                if !saved.isEmpty {
                    picks(plan).leadSurface()
                    CardCreditsView(state: state, cards: saved, credits: plan.credits) { editor = CardDraft(card: $0) }.reportSurface()
                    results(plan).reportSurface()
                    reviews(plan, saved: saved).reportSurface()
                    PurchaseCalculator(state: state, plan: plan).reportSurface()
                }
            }
        }
        .foregroundStyle(Color.text)
        .sheet(item: $editor) { CardEditor(state: state, draft: $0) }
        .onChange(of: state.currency) { editor = nil }
    }

    private func name(_ id: String) -> String {
        state.preferences.cards.first { $0.id.uuidString == id }?.name ?? "Card"
    }
    private func amount(_ value: Decimal) -> String { money(value, state.currency, cents: true) }
    private func day(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }

    // MARK: Before any card has terms

    private func start(_ plan: CardPlan) -> some View {
        EmptyMessage(symbol: "creditcard", title: "Which card should you use?",
                     detail: "Tell Stashed which cards you hold. It works out the best one for each kind of purchase, on this Mac.", scene: .road) {
            VStack(spacing: Space.x3) {
                if plan.cardSpending > 0 {
                    Text("In the last 12 months you put \(amount(plan.cardSpending)) on cards, most of it on "
                         + ListFormatter.localizedString(byJoining: Array(plan.topCategories.prefix(3))) + ".")
                        .font(.role(.body)).foregroundStyle(Color.textSecondary).multilineTextAlignment(.center)
                }
                if unlinked.isEmpty {
                    Button("Add a card") { editor = CardDraft(account: nil) }.buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("card-new")
                }
            }
        }
    }

    // MARK: Setup

    private var setup: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("Which card is this?", info: "Terms come with the app. Nothing is looked up online, so no one learns which cards you hold.")
            VStack(spacing: 0) {
                Rule()
                ForEach(unlinked) { account in
                    let mine = CardCatalog.all.filter { SpendingCategory.key(account.institution).contains(SpendingCategory.key($0.issuer)) }
                    HStack(spacing: Space.x3) {
                        AccountLabel(account, digits: state.overlay.accountSuffixes[account.id])
                        Spacer(minLength: Space.x3)
                        Menu("Choose card") {
                            ForEach(mine) { card in Button(card.name) { editor = CardDraft(account: account, template: card) } }
                            if !mine.isEmpty { Divider() }
                            Button("All cards…") { editor = CardDraft(account: account) }
                        }.fixedSize().accessibilityLabel("Choose card for " + state.label(for: account))
                            .accessibilityIdentifier("card-choose-" + account.id)
                    }.padding(.vertical, Space.x3)
                    Rule()
                }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("card-setup")
    }

    // MARK: Reminders

    private func reminders(_ plan: CardPlan) -> some View {
        VStack(spacing: 0) {
            ForEach(plan.reminders) { reminder in
                switch reminder {
                case .limit(let limit):
                    AttentionRow("Limit", title: limit.left > 0 ? "\(name(limit.card)) has \(amount(limit.left)) of its bonus limit left" : "\(name(limit.card)) has used its bonus limit",
                                 info: limit.left > 0 ? "Purchases beyond it earn the lower rate until \(day(limit.lastDay))."
                                    : "Purchases earn the lower rate until \(day(limit.lastDay)). The list below already allows for that.") { EmptyView() }
                case .activate(let card, let rule):
                    AttentionRow("Activate", title: "Turn on \(rewardText(rule.rate, plan, card)) for \(ruleNames(rule)) with \(name(card))",
                                 info: "Activate it with the card’s issuer first, then mark it here. Until then Stashed counts the base rate."
                                    + (rule.through.map { " It ends \(day($0))." } ?? ""), urgent: true) {
                        Button("I’ve activated it") { activate(rule, card: card) }.accessibilityIdentifier("card-activated")
                    }
                case .fee(let card, let fee, let due):
                    AttentionRow("Fee due", title: "\(name(card)) charges its \(amount(fee)) fee around \(day(due))",
                                 info: "See below whether what it earns covers the fee.") { EmptyView() }
                case .credits(let card, let items, let last):
                    AttentionRow("Ends soon", title: "\(amount(items.reduce(0) { $0 + $1.left })) in \(name(card)) credits \(items.contains(where: \.isRough) ? "ends around" : "ends") \(day(last))",
                                 brief: ListFormatter.localizedString(byJoining: items.map(\.credit.name)), symbol: "gift.fill") { EmptyView() }
                case .bonus(let card, let bonus):
                    AttentionRow("Welcome bonus", title: "Spend \(amount(bonus.left)) more with \(name(card)) by \(day(bonus.terms.ends))",
                                 brief: "\(amount(bonus.perDay)) a day", amount: amount(bonus.terms.worth), urgent: true, symbol: "gift.fill") { EmptyView() }
                }
                Rule()
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("card-reminders")
    }

    private func activate(_ rule: EarningRule, card: String) {
        state.updatePreferences { preferences in
            guard let index = preferences.cards.firstIndex(where: { $0.id.uuidString == card }), var program = preferences.cards[index].program,
                  let item = program.rules.firstIndex(where: { $0.id == rule.id }) else { return }
            program.rules[item].isActivated = true
            preferences.cards[index].setProgram(program)
        }
    }

    // MARK: Use this card for

    private func picks(_ plan: CardPlan) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("Use this card for", info: "The most back on your next purchase today. Points count at the value you set, marked ~.") {
                Button("Add card") { editor = CardDraft(account: nil) }.accessibilityIdentifier("card-new")
            }
            VStack(spacing: 0) {
                Rule()
                ForEach(plan.picks) { pick in
                    pickRow(pick, plan: plan, limit: limit(pick, in: plan)) { CategoryLabel(category: pick.category).font(.role(.bodyStrong)) }
                    Rule()
                }
                if let other = plan.everythingElse {
                    pickRow(other, plan: plan, limit: nil) { Text(plan.picks.isEmpty ? "Every purchase" : "Everything else").font(.role(.bodyStrong)) }
                    Rule()
                }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("card-picks")
    }

    private func limit(_ pick: CardPlan.Pick, in plan: CardPlan) -> CardPlan.Limit? {
        plan.limits.first { $0.card == pick.card && $0.cap.id == pick.rule?.capID }
    }

    private func pickRow(_ pick: CardPlan.Pick, plan: CardPlan, limit: CardPlan.Limit?, @ViewBuilder label: () -> some View) -> some View {
        let excluded = pick.rule?.excluded ?? []
        let points = plan.cards.first { $0.id == pick.card }?.points(for: pick.rate)
        let notes = [points.map { cardRate($0, points: true) + " points" }, limit.map { "\(amount($0.left)) left at this rate until \(day($0.lastDay))" },
                     excluded.isEmpty ? nil : "Not at " + ListFormatter.localizedString(byJoining: excluded)].compactMap { $0 }
        return HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
            label().frame(width: 190, alignment: .leading)
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(name(pick.card))
                if !notes.isEmpty { Caption(notes.joined(separator: ". ")) }
            }
            Spacer(minLength: Space.x2)
            Text(rewardText(pick.rate, plan, pick.card)).font(.role(.figure))
        }.padding(.vertical, Space.x3).accessibilityElement(children: .combine)
    }

    // MARK: Earned and missed

    @ViewBuilder private func results(_ plan: CardPlan) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("The last 12 months", info: "Estimated from posted purchases and the terms you saved, less refunds.")
            if plan.categories.isEmpty {
                Text("No purchases on a linked card yet. Link a card to its account to see what it earns.").foregroundStyle(Color.textSecondary)
            } else {
                HStack(alignment: .top, spacing: Space.x10) {
                    Figure(label: "Earned", value: "~" + amount(plan.earned), lead: true, identifier: "card-estimate")
                    Figure(label: "Missed by using another card", value: "~" + amount(plan.missed), identifier: "card-missed")
                    Spacer(minLength: 0)
                }
                let linked = Set(state.preferences.cards.compactMap(\.accountID))
                let accounts = state.snapshot.accounts.filter { $0.kind == .credit && $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }
                let rows = plan.categories.flatMap(\.rows)
                CoverageNote(accounts: accounts.filter { linked.contains($0.id) }.count, of: accounts.count, from: rows.map(\.date).min(), through: rows.map(\.date).max(),
                             leftOut: accounts.filter { !linked.contains($0.id) }.map(state.label(for:)))
                Grid(alignment: .trailing, horizontalSpacing: Space.x5, verticalSpacing: Space.x3) {
                    GridRow {
                        Caption("Category").gridColumnAlignment(.leading)
                        Caption("Spent"); Caption("Earned"); Caption("Missed")
                        Color.clear.frame(width: 12, height: 1)
                    }
                    ForEach(plan.categories.prefix(10)) { item in
                        GridRow {
                            CategoryLabel(category: item.category).frame(maxWidth: .infinity, alignment: .leading)
                            Text(amount(item.spent)).font(.role(.amount)).foregroundStyle(Color.textSecondary)
                            Text("~" + amount(item.earned)).font(.role(.amount))
                            Text(item.missed > 0 ? "~" + amount(item.missed) : "None").font(.role(.amount))
                                .foregroundStyle(item.missed > 0 ? Color.text : Color.textSecondary)
                            Button {
                                state.openLedger(selection: LedgerSelection(label: item.category + " on cards, last 12 months", rows: item.rows), allTime: true)
                            } label: { RowDisclosure().frame(width: Metrics.minimumTarget, height: Metrics.minimumTarget).contentShape(Rectangle()) }
                                .buttonStyle(.row).accessibilityLabel("Show \(item.category) purchases")
                                .accessibilityIdentifier("card-category-" + item.id)
                        }
                    }
                }.font(.role(.body))
                if plan.categories.count > 10 { Caption("The 10 largest of \(plan.categories.count) categories. The totals count them all.") }
            }
        }
    }

    // MARK: Keep, downgrade or cancel

    private func reviews(_ plan: CardPlan, saved: [CardPreference]) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("Your cards", info: "A fee is worth paying when the card earns more than your next-best card would have on the same purchases. Points count at the value you set. Credits count at what you used in the last 12 months, or at the amount you gave while there is less than a year of records and it is higher. Insurance and sign-up offers aren’t counted.")
            VStack(spacing: 0) {
                Rule()
                ForEach(plan.reviews) { review in
                    if let card = saved.first(where: { $0.id.uuidString == review.id }) { reviewRow(review, card: card, plan: plan) }
                    Rule()
                }
            }
            if !plan.unmatchedPayouts.isEmpty {
                Caption("\(amount(plan.unmatchedPayouts.reduce(0) { $0 + $1.amount })) in rewards deposits could belong to more than one card, so it isn’t compared with an estimate.")
            }
        }
    }

    private func reviewRow(_ review: CardPlan.Review, card: CardPreference, plan: CardPlan) -> some View {
        let program = card.earning, template = CardCatalog.template(program.catalogID)
        let account = state.snapshot.accounts.first { $0.id == card.accountID }
        return VStack(alignment: .leading, spacing: Space.x3) {
            HStack(alignment: .center, spacing: Space.x3) {
                CardArt(issuer: template?.issuer ?? account?.institution ?? card.name)
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text(card.name).font(.role(.bodyStrong))
                    Caption([account.map(state.label(for:)), card.annualFee > 0 ? amount(card.annualFee) + " a year" : "No annual fee"].compactMap { $0 }.joined(separator: ", "))
                }
                Spacer(minLength: Space.x3)
                advice(review.advice)
                Button("Edit") { editor = CardDraft(card: card) }.controlSize(.small)
                    .accessibilityLabel("Edit " + card.name).accessibilityIdentifier("card-edit-" + card.id.uuidString)
            }
            Text(reasoning(review, plan: plan)).font(.role(.body)).foregroundStyle(Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(review.value == nil ? [] : plan.limits.filter { $0.card == review.id }) { limit in
                VStack(alignment: .leading, spacing: Space.x1) {
                    HStack {
                        Caption(limitName(limit, program: program, template: template) + ", through " + day(limit.lastDay))
                        Spacer()
                        Caption("\(amount(limit.used)) of \(amount(limit.cap.amount)) used")
                    }
                    Meter(fraction: amountValue(limit.share), tint: limit.share >= Decimal(8) / 10 ? .caution : .accent, overIsAttention: false)
                }.accessibilityElement(children: .combine)
            }
            if let check = review.check { payout(check, card: card.name) }
            if let template, CardTemplate.isStale(program.checkedOn, asOf: state.reference) {
                HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                    StatusLabel("Terms last checked \((program.checkedOn ?? template.checkedOn()).formatted(date: .abbreviated, time: .omitted)). They may have changed.", .attention)
                    Link("Open the issuer’s page", destination: template.source).font(.role(.caption))
                }
            }
        }.padding(.vertical, Space.x4).accessibilityElement(children: .contain).accessibilityIdentifier("card-review-" + card.id.uuidString)
    }

    /// The bonuses a limit covers, so a card with several says which bar is which.
    private func limitName(_ limit: CardPlan.Limit, program: CardProgram, template: CardTemplate?) -> String {
        let names = program.rules.filter { $0.capID == limit.cap.id && $0.isInEffect(on: state.reference, calendar: .current) }.map {
            template?.label(categories: Set($0.categories), included: Set($0.included)) ?? ruleNames($0)
        }
        return names.isEmpty ? "Bonus limit" : ListFormatter.localizedString(byJoining: names)
    }

    private func payout(_ check: CashbackCheck, card: String) -> some View {
        Button {
            state.openLedger(selection: LedgerSelection(label: card + " rewards deposits", rows: check.payouts), allTime: true)
        } label: {
            HStack(spacing: Space.x2) {
                Caption("The bank paid \(amount(check.received)) in the last 12 months, "
                        + (check.difference == 0 ? "the same as this estimate." : "\(amount(abs(check.difference))) \(check.difference > 0 ? "more" : "less") than this estimate.")
                        + " Payouts often cover an earlier period.")
                RowDisclosure()
            }.contentShape(Rectangle())
        }.buttonStyle(.row).accessibilityIdentifier("card-payouts")
    }

    @ViewBuilder private func advice(_ advice: CardPlan.Advice) -> some View {
        switch advice {
        case .keep, .keepNoFee: StatusLabel("Keep", .positive)
        case .downgrade: StatusLabel("Consider a no-fee version", .attention)
        case .cancel: StatusLabel("Consider canceling", .attention)
        case .tooEarly, .unlinked: Caption("Not enough to judge")
        }
    }

    private func reasoning(_ review: CardPlan.Review, plan: CardPlan) -> String {
        let use = plan.credits.first { $0.card == review.id }?.use, credits = review.card.creditsUsed
        let fee = amount(review.card.annualFee) + " fee"
            + (credits > 0 ? " with the \(amount(credits)) in credits you \(use?.basis == .recorded ? "used" : "say you use")" : "")
        guard let value = review.value else { return "Link this card to its account to see what it earns." }
        let earned = value.purchases.isEmpty ? "No purchases in the last 12 months."
            : "Earned about \(amount(value.earned)) in the last 12 months"
                + (plan.cards.count > 1 ? ", \(value.beyond >= 0 ? amount(value.beyond) + " more" : amount(-value.beyond) + " less") than your next-best card would have." : ".")
        switch review.advice {
        case .unlinked: return "Link this card to its account to see what it earns."
        case .keepNoFee: return earned + " It has no fee, so keeping it costs nothing."
        case .tooEarly(let since):
            return earned + (since.map { " Records start \($0.formatted(date: .abbreviated, time: .omitted)). " } ?? " ") + "Stashed needs a full year to weigh the \(fee)."
        case .keep: return earned + " That covers the \(fee)."
        case .downgrade: return earned + " That doesn’t cover the \(fee). Ask the issuer about a version without one."
        case .cancel: return earned + " Another card would earn as much, and that doesn’t cover the \(fee)."
        }
    }
}

/// What a card returns on a purchase. Points rest on the value the person gave them, so they carry a tilde.
private func rewardText(_ rate: Decimal, _ plan: CardPlan, _ card: String) -> String {
    (plan.cards.first { $0.id == card }?.pointValue == nil ? "" : "~") + rateText(rate)
}

/// A rate held as a fraction: 0.015 reads "1.5%".
func rateText(_ rate: Decimal) -> String { rate.formatted(.percent.precision(.fractionLength(0...2))) }

func ruleNames(_ rule: EarningRule) -> String {
    let all = rule.categories + rule.included
    return all.isEmpty ? "every purchase" : ListFormatter.localizedString(byJoining: all)
}
