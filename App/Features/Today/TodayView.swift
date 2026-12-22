import FinanceCore
import FinanceIntelligence
import SwiftUI

/// Everything Today shows, worked out once per change to the ledger instead of on every redraw.
private struct TodayReport: Sendable {
    var safe: [SafeToSpend] = []
    /// The chosen account's forecast as it stands, and with the change being tried.
    var base: CashForecast?
    var dueEvents: [ForecastEvent] = []
    var forecast: CashForecast?
    var past: [BalancePoint] = []
    var problems: [PossibleProblem] = []
    var uncategorized = 0
    var transfers = 0
    var recurring = 0
    var budgets: [BudgetSnapshot] = []
    var worth: Decimal?
    var worthTrend: [Decimal] = []
    var recent: SpendingChange?

    var reviewCount: Int { problems.count + uncategorized + transfers + recurring }
}

private struct BudgetSnapshot: Identifiable, Sendable {
    let limit: BudgetLimit
    let activity: BudgetActivity
    var id: UUID { limit.id }
    var left: Decimal { limit.limit - activity.spent }
    var fraction: Decimal { limit.limit > 0 ? activity.spent / limit.limit : 0 }
}

/// The first screen: what is safe to spend before the next pay, where the balance is heading,
/// what needs a decision and what is due. Every figure comes from code on this Mac.
struct TodayView: View {
    let state: AppState
    @State private var loaded: Request?
    @State private var result: TodayReport?
    private var report: TodayReport? { loaded == request ? result : nil }
    @State private var accountID: String?
    @State private var horizon = 30
    @State private var trial: Decimal?
    @State private var trialText = ""
    @State private var showingTrial = false
    @State private var showingReserves = false
    @State private var cushionText = ""
    @State private var showingCushion = false
    @State private var width: CGFloat = 1000
    @State private var scroll = ScrollPosition()

    private struct Request: Equatable, Sendable {
        var revision: UInt64
        var currency: String
        var day: Date
        var records: PlanningRecords
        var decisions: ReviewDecisions
        var saving: [SavingsPlan]
        var budgets: [BudgetLimit]
        var accountID: String?
        var horizon: Int
        var trial: Decimal?
    }

    private var calendar: Calendar { .current }
    private var today: Date { calendar.startOfDay(for: state.reference) }
    private var currency: String { state.currency }
    private var wide: Bool { width >= 860 }

    private var request: Request {
        Request(revision: state.ledgerRevision, currency: currency, day: today, records: state.records, decisions: state.reviewDecisions,
                saving: state.preferences.goals, budgets: state.preferences.budgets, accountID: accountID, horizon: horizon, trial: trial)
    }

    var body: some View {
        let query = request
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionGap) {
                header
                if state.snapshot.accounts.isEmpty {
                    firstAccount
                } else if let report {
                    LedgerHealthView(state: state)
                    lead(report).reportSurface()
                    if !report.budgets.isEmpty { budgetStrip(report.budgets) }
                    lists(report).reportSurface()
                    TodayInsights(state: state, events: report.base?.events, wide: wide)
                    recent(report).reportSurface()
                } else {
                    ProgressView("Working out today").frame(maxWidth: .infinity).padding(Space.x12)
                }
            }
            .padding(.horizontal, Metrics.screenInset).padding(.vertical, Space.x6)
            .frame(maxWidth: Metrics.contentWidth + 2 * Metrics.screenInset, alignment: .leading).frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
        .scrollPosition($scroll)
        .onChange(of: currency) { resetTrial() }
        .onChange(of: accountID) { resetTrial() }
        .task(id: query) {
            guard state.isReady, state.reviewIsPrepared, !state.snapshot.accounts.isEmpty, query == request else { return }
            let analytics = state.analytics, bills = state.activeBills, through = state.throughToday, reference = state.reference
            let problems = state.possibleProblems, uncategorized = state.reviewGroupCount
            let transfers = state.suggestedTransfers.count, recurring = state.recurringToReview.count
            guard var next = try? await state.screenReport(for: query, build: {
                try Self.load(query, analytics: analytics, bills: bills, through: through, reference: reference)
            }), !Task.isCancelled, state.reviewIsPrepared, query == request else { return }
            next.problems = problems
            next.uncategorized = uncategorized
            next.transfers = transfers
            next.recurring = recurring
            result = next
            loaded = query
            #if DEBUG
            // Lets a design check capture the screen below the fold: `-stashedScrollY 900`.
            let offset = UserDefaults.standard.double(forKey: "stashedScrollY")
            if offset > 0 {
                try? await Task.sleep(for: .seconds(1.5))
                scroll.scrollTo(y: offset)
            }
            #endif
        }
        .accessibilityIdentifier("today")
    }

    // MARK: Working it out

    nonisolated private static func load(_ query: Request, analytics: LedgerAnalytics, bills: [RecurringPayment],
                                         through: Date, reference: Date) throws -> TodayReport {
        let accountID = query.accountID, horizon = query.horizon, trial = query.trial
        let today = query.day, calendar = analytics.calendar
        let context = ForecastContext(analytics: analytics, bills: bills, through: through, records: query.records)
        var result = TodayReport()
        result.safe = context.safeToSpend(goals: query.saving)
        try Task.checkCancellation()
        if let chosen = result.safe.first(where: { $0.accountID == accountID }) ?? result.safe.first {
            result.base = context.cashForecast(accountID: chosen.accountID, days: horizon)
            // A monthly payday can fall just beyond the 30-day plot.
            let schedule = chosen.days >= horizon && chosen.payName != nil
                ? context.cashForecast(accountID: chosen.accountID, days: chosen.days + 1) : result.base
            result.dueEvents = schedule?.events ?? []
            result.forecast = trial.flatMap {
                context.cashForecast(accountID: chosen.accountID, days: horizon,
                                   whatIfs: [.once(name: "Purchase", amount: -$0, date: reference)])
            } ?? result.base
            if let account = context.ledger.accounts.first(where: { $0.id == chosen.accountID }) {
                result.past = context.pastBalances(of: account, days: 14)
            }
        }
        try Task.checkCancellation()
        result.worthTrend = analytics.netWorthHistory(ending: through).map(\.amount)
        result.worth = result.worthTrend.last
        result.budgets = analytics.outerBudgets(query.budgets).map { limit in
            BudgetSnapshot(limit: limit, activity: analytics.budgetActivity(category: limit.category, month: today, through: through))
        }.sorted { left, right in
            left.fraction == right.fraction ? left.limit.category < right.limit.category : left.fraction > right.fraction
        }
        if let start = calendar.date(byAdding: .day, value: -29, to: today), let before = calendar.date(byAdding: .day, value: -30, to: start),
           let end = calendar.date(byAdding: .day, value: 1, to: today) {
            result.recent = analytics.spendingChange(from: DateInterval(start: before, end: start), to: DateInterval(start: start, end: end))
        }
        return result
    }

    private func chosen(_ report: TodayReport) -> SafeToSpend? {
        report.safe.first { $0.accountID == accountID } ?? report.safe.first
    }

    private func accountName(_ id: String) -> String {
        state.snapshot.accounts.first { $0.id == id }.map(state.label(for:)) ?? "Account"
    }

    private func day(_ date: Date, weekday: Bool = false) -> String {
        date.formatted(weekday ? .dateTime.weekday(.abbreviated).month(.abbreviated).day() : .dateTime.month(.abbreviated).day())
    }

    // MARK: Header

    private var header: some View {
        ScreenHeader("Today", subtitle: state.reference.formatted(.dateTime.weekday(.wide).month(.wide).day())) {
            if let report, report.safe.count > 1, let current = chosen(report) {
                Picker("Account", selection: Binding(get: { current.accountID }, set: { accountID = $0 })) {
                    ForEach(report.safe) { Text(accountName($0.accountID)).tag($0.accountID) }
                }
                .labelsHidden().fixedSize().accessibilityLabel("Account").accessibilityIdentifier("today-account")
            }
            if report?.base != nil {
                Button(trial == nil ? "Try a change" : "Change tried") { showingTrial = true }
                    .accessibilityIdentifier("today-try")
                    .popover(isPresented: $showingTrial, arrowEdge: .bottom) { trialForm }
            }
        }
    }

    private var firstAccount: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Your first account").font(.role(.heading))
            Text("Connect your accounts to track cash flow, upcoming bills and spending.")
                .font(.role(.body)).foregroundStyle(.textSecondary).frame(maxWidth: 440, alignment: .leading)
            HStack {
                Button("Connect a bank") { state.add(.plaid) }.buttonStyle(.borderedProminent)
                Button("Import a statement") { state.add(.file) }
                Button("Add a balance") { state.add(.manual) }
            }
        }
        .padding(.vertical, Space.x8).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Safe to spend and the forecast

    @ViewBuilder private func lead(_ report: TodayReport) -> some View {
        if let safe = chosen(report), let forecast = report.forecast {
            let pay = safe.payName
            let chart = VStack(alignment: .leading, spacing: Space.x3) {
                SectionHeader("Balance forecast", detail: accountName(safe.accountID)) {
                    Picker("Days ahead", selection: $horizon) {
                        Text("30 days").tag(30)
                        Text("60").tag(60)
                        Text("90").tag(90)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityLabel("Days ahead")
                }
                if let trial {
                    HStack(spacing: Space.x2) {
                        Text("Showing a purchase of \(money(trial, currency)) today. Safe to spend doesn’t include it.")
                            .font(.role(.caption)).foregroundStyle(.textSecondary)
                        Button("Clear") { self.trial = nil; trialText = "" }.controlSize(.small)
                    }
                }
                TodayForecastChart(forecast: forecast, past: report.past, now: state.reference, currency: currency)
                    .id(safe.accountID)
            }
            if wide {
                HStack(alignment: .top, spacing: Space.x10) {
                    safeColumn(safe, pay: pay).frame(width: min(420, max(320, width * 0.35)))
                    chart
                }
            } else {
                VStack(alignment: .leading, spacing: Space.x8) { safeColumn(safe, pay: pay); chart }
            }
        } else {
            EmptyMessage(symbol: "calendar.badge.clock", title: "No forecast yet",
                         detail: "Safe to spend needs a checking or savings account with a balance from the last \(CashForecaster.oldestBalance) days and 13 weeks of transactions before it.")
        }
    }

    private func safeColumn(_ safe: SafeToSpend, pay: String?) -> some View {
        let short = safe.available < 0
        let period = pay == nil ? "for \(safe.days) days" : "until payday"
        let last = calendar.date(byAdding: .day, value: -1, to: safe.until) ?? safe.until
        let estimate = safe.estimatedFrom != nil || safe.bills > 0
        return VStack(alignment: .leading, spacing: Space.x2) {
            HStack(spacing: Space.x3) {
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text(short ? "Shortfall \(period)" : "Safe to spend \(period)").font(.role(.heading))
                    Text((estimate ? "~" : "") + money(abs(safe.available), currency)).font(.role(.figureLead))
                        .foregroundStyle(short ? Color.loss : Color.text)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .accessibilityIdentifier("today-safe")
                }
                Spacer(minLength: Space.x1)
                if safe.balance > 0, !short, safe.available <= safe.balance {
                    let share = amountValue(safe.available / safe.balance)
                    Gauge(value: share) {
                        Text("Share of balance available")
                    } currentValueLabel: {
                        Text(share.formatted(.percent.precision(.fractionLength(0)))).font(.role(.caption))
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .tint(Color.gain)
                    .help("Available after planned payments and reserves")
                }
            }
            VStack(alignment: .leading, spacing: Space.x1) {
                if short {
                    Text("Bills and reserves exceed the available balance.")
                } else if safe.days > 1 {
                    Text("\(money(safe.perDay, currency)) per day through \(day(last))").font(.role(.bodyStrong))
                }
                if let pay {
                    Text("\(pay) expected \(day(safe.until, weekday: true))")
                } else {
                    Text("No regular pay found for this account.")
                }
            }
            .font(.role(.body)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Balance and reserves", isExpanded: $showingReserves) {
                VStack(spacing: 0) {
                    sumRow(safe.estimatedFrom.map { "Estimated from " + day($0) } ?? "Balance",
                           (safe.estimatedFrom == nil ? "" : "~") + money(safe.balance, currency, cents: true))
                    let bills = safe.bills - safe.debtPayments - safe.savingsTransfers
                    sumRow("Bills through \(day(last))", (bills > 0 ? "~" : "") + money(-bills, currency))
                    if safe.savingsTransfers > 0 { sumRow("To savings", "~" + money(-safe.savingsTransfers, currency)) }
                    if safe.debtPayments > 0 { sumRow("Cards and loans", "~" + money(-safe.debtPayments, currency)) }
                    if safe.setAside > 0 { sumRow("Reserved for goals", money(-safe.setAside, currency)) }
                    if safe.cushion > 0 { sumRow("Cushion", money(-safe.cushion, currency)) }
                }
                .padding(.top, Space.x2)
            }
            .font(.role(.bodyStrong)).padding(.vertical, Space.x1)
            Rule()
            let range = safe.afterUsualSpending
            if range.lowerBound == safe.available && range.upperBound == safe.available {
                Caption("No additional everyday spending is projected for this account.")
            } else {
                VStack(alignment: .leading, spacing: Space.x1) {
                    Caption("Left after usual spending")
                    Text("~" + money(range.lowerBound, currency)
                         + (range.lowerBound == range.upperBound ? "" : " to " + money(range.upperBound, currency)))
                        .font(.role(.amountStrong)).foregroundStyle(range.lowerBound < 0 ? Color.attention : Color.text)
                }
            }
            if let from = safe.estimatedFrom {
                HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(Color.caution).accessibilityHidden(true)
                    Text("Since \(day(from)), the estimate assumes expected pay, bills and the higher end of usual spending.")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Add data") { state.add() }.controlSize(.small)
                }
                .font(.role(.caption)).foregroundStyle(.textSecondary).padding(.top, Space.x3)
                .accessibilityElement(children: .contain).accessibilityIdentifier("today-estimated")
            }

            HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                Button(safe.cushion > 0 ? "Change cushion" : "Add a cushion") {
                    cushionText = safe.cushion > 0 ? "\(safe.cushion)" : ""
                    showingCushion = true
                }
                .controlSize(.small).accessibilityIdentifier("today-cushion")
                .popover(isPresented: $showingCushion, arrowEdge: .bottom) { cushionForm }
                if safe.setAside > 0 {
                    Button("Savings goals") { state.destination = .savings }.buttonStyle(.link)
                }
            }
            .padding(.top, Space.x1)
        }
        .padding(Space.x5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.well, in: RoundedRectangle(cornerRadius: Radius.container))
    }

    private func budgetStrip(_ budgets: [BudgetSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            SectionHeader(today.formatted(.dateTime.month(.wide)) + " budgets") {
                Button("All budgets") { openBudget(nil) }.buttonStyle(.link)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.x4), count: min(wide ? 3 : 2, budgets.count)),
                      spacing: Space.x3) {
                ForEach(budgets.prefix(wide ? 3 : 2)) { budget in
                    Button { openBudget(budget.id) } label: {
                        VStack(alignment: .leading, spacing: Space.x2) {
                            HStack(spacing: Space.x2) {
                                CategoryIcon(category: budget.limit.category)
                                Text(budget.limit.category).font(.role(.bodyStrong)).lineLimit(1)
                                Spacer(minLength: Space.x1)
                                Text(money(abs(budget.left), currency) + (budget.left < 0 ? " over" : " left"))
                                    .font(.role(.amountStrong)).foregroundStyle(budget.left < 0 ? Color.attention : Color.text)
                            }
                            Meter(fraction: amountValue(budget.fraction), tint: .category(budget.limit.category),
                                  marker: budget.activity.finished ? nil : budget.activity.elapsedFraction)
                            Caption(money(budget.activity.spent, currency) + " of " + money(budget.limit.limit, currency) + " spent")
                        }
                        .padding(Space.x3)
                        .background(Color.well, in: RoundedRectangle(cornerRadius: Radius.element))
                        .contentShape(Rectangle())
                        .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.row)
                    .accessibilityIdentifier("today-budget-" + SpendingCategory.key(budget.limit.category))
                }
            }
        }
    }

    private func openBudget(_ id: UUID?) {
        state.selectionDate = today
        state.budgetRequest = id
        state.destination = .budgets
    }

    private func sumRow(_ label: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            Rule()
            HStack {
                Text(label)
                Spacer(minLength: Space.x3)
                Text(value).font(.role(.amount))
            }
            .font(.role(.body)).padding(.vertical, Space.x2)
        }
    }

    private func amount(_ text: String) -> Decimal? {
        parsedMoney(text, currency: currency).flatMap { $0 > 0 ? $0 : nil }
    }

    private var cushionForm: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Text("Cushion").font(.role(.bodyStrong))
            Text("An amount to always leave in the account. Safe to spend stops short of it.")
                .font(.role(.body)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            TextField("Amount (\(currency))", text: $cushionText).textFieldStyle(.roundedBorder).accessibilityIdentifier("today-cushion-amount")
                .onSubmit(saveCushion)
            HStack {
                Button("No cushion") { applyCushion(0) }
                Spacer()
                Button("Save", action: saveCushion).buttonStyle(.borderedProminent).disabled(amount(cushionText) == nil)
            }
        }
        .padding(Space.x4).frame(width: 280)
    }

    private func saveCushion() {
        guard let value = amount(cushionText) else { return }
        applyCushion(value)
    }

    private func applyCushion(_ value: Decimal) {
        guard let report, let safe = chosen(report), state.setCushion(value, for: safe.accountID) else { return }
        showingCushion = false
    }

    private var trialForm: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Text("Try a purchase").font(.role(.bodyStrong))
            Text("See where the balance would go if you spent this today. This preview won’t change your records.")
                .font(.role(.body)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            TextField("Amount (\(currency))", text: $trialText).textFieldStyle(.roundedBorder).accessibilityIdentifier("today-try-amount")
                .onSubmit(saveTrial)
            if let report, let trial, let tried = report.forecast, let base = report.base, let low = tried.lowestDay,
               let change = tried.lowestChange(from: base) {
                Text("The low end falls to ~\(money(low.balance.lowerBound, currency)) on \(day(low.date)), \(money(-change, currency)) lower."
                     + (tried.shortfallDate.map { " It could dip below your cushion from \(day($0))." } ?? ""))
                    .font(.role(.body)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("today-try-result")
                    .id(trial)
            }
            HStack {
                Button("Clear") { trial = nil; trialText = ""; showingTrial = false }.disabled(trial == nil)
                Spacer()
                Button("Show", action: saveTrial).buttonStyle(.borderedProminent).disabled(amount(trialText) == nil)
            }
        }
        .padding(Space.x4).frame(width: 300)
    }

    private func resetTrial() {
        trial = nil
        trialText = ""
        showingTrial = false
        showingCushion = false
    }

    private func saveTrial() {
        guard let value = amount(trialText) else { return }
        trial = value
    }

    // MARK: To review and what is due

    @ViewBuilder private func lists(_ report: TodayReport) -> some View {
        if wide {
            HStack(alignment: .top, spacing: Space.x10) {
                review(report)
                if let safe = chosen(report), report.base != nil {
                    due(safe, report.dueEvents).frame(width: min(420, max(320, width * 0.35)))
                }
            }
        } else {
            VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                review(report)
                if let safe = chosen(report), report.base != nil { due(safe, report.dueEvents) }
            }
        }
    }

    private func review(_ report: TodayReport) -> some View {
        let shown = Array(report.problems.prefix(3))
        return VStack(alignment: .leading, spacing: Space.x3) {
            SectionHeader("To review") {
                if report.reviewCount > 0 {
                    Button("Show all \(report.reviewCount)") { state.destination = .review }
                        .buttonStyle(.link).accessibilityIdentifier("today-review-all")
                }
            }
            if report.reviewCount == 0 {
                EmptyMessage(symbol: "checkmark.circle", title: "Nothing to review",
                             detail: "Late bills, overdue refunds, renewals and transactions without a category are listed here.")
            } else {
                VStack(spacing: 0) {
                    Rule()
                    ForEach(shown) { problem in
                        problemRow(problem)
                        Rule()
                    }
                    if report.problems.count > shown.count {
                        countRow("More", AppState.count(report.problems.count - shown.count, "more finding"), "Charges and refunds Stashed noticed.")
                    }
                    if report.uncategorized > 0 {
                        countRow("Categories", AppState.count(report.uncategorized, "merchant") + (report.uncategorized == 1 ? " needs" : " need") + " a category",
                                 "Stashed wasn’t sure enough to file these on its own.")
                    }
                    if report.transfers > 0 {
                        countRow("Transfers", AppState.count(report.transfers, "possible transfer") + " between your accounts",
                                 "Two rows that look like one movement of money.")
                    }
                    if report.recurring > 0 {
                        countRow("Recurring", AppState.count(report.recurring, "repeating charge") + " to confirm",
                                 "The forecast includes these until you mark them as nonrecurring.")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("today-review")
    }

    private func kind(_ problem: PossibleProblem) -> (label: String, urgent: Bool) {
        switch problem.kind {
        case .billLate: ("Late", true)
        case .refundOverdue: ("Overdue", true)
        case .duplicate: ("Duplicate", true)
        case .unusualCharge: ("Unusual", true)
        case .fees: ("Fees", false)
        case .trialEnded: ("Trial ended", false)
        case .chargeStopped: ("Stopped", false)
        case .renewalDue: ("Renewal", false)
        }
    }

    private func kindLabel(_ text: String, urgent: Bool) -> some View {
        HStack(spacing: Space.x1) {
            if urgent { Image(systemName: "exclamationmark.triangle.fill").imageScale(.small).accessibilityHidden(true) }
            Text(text)
        }
        .font(.role(.bodyStrong)).foregroundStyle(urgent ? Color.attention : Color.textSecondary)
        .frame(width: 96, alignment: .leading)
    }

    private func problemRow(_ problem: PossibleProblem) -> some View {
        let kind = kind(problem)
        let estimate = [.billLate, .renewalDue].contains(problem.kind)
        return HStack(alignment: .top, spacing: Space.x3) {
            kindLabel(kind.label, urgent: kind.urgent)
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(problem.title).font(.role(.bodyStrong))
                Text(problem.detail).font(.role(.caption)).foregroundStyle(.textSecondary).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.x2)
            if let row = problem.evidence.first {
                Text((estimate ? "~" : "") + money(abs(row.amount), row.currencyCode(in: state.snapshot) ?? currency, cents: true))
                    .font(.role(.amount))
                Button("Show charges") { state.openLedger(transaction: row) }.controlSize(.small)
            }
            Button("Review") { state.destination = .review }.controlSize(.small)
        }
        .padding(.vertical, Space.x3)
        .accessibilityElement(children: .contain)
    }

    private func countRow(_ label: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: Space.x3) {
                kindLabel(label, urgent: false)
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text(title).font(.role(.bodyStrong))
                    Text(detail).font(.role(.caption)).foregroundStyle(.textSecondary)
                }
                Spacer(minLength: Space.x2)
                Button("Review") { state.destination = .review }.controlSize(.small)
            }
            .padding(.vertical, Space.x3)
            Rule()
        }
    }

    private func due(_ safe: SafeToSpend, _ schedule: [ForecastEvent]) -> some View {
        // Bills before the next pay, then the pay itself. The amounts are what earlier charges
        // were, so each carries a tilde; bills show no sign, as the list is of money going out.
        let events = schedule.filter { $0.kind == .bill ? $0.date < safe.until : $0.kind == .pay && $0.date <= safe.until }
        let hasPay = safe.payName != nil
        let shown = Array(events.prefix(8))
        return VStack(alignment: .leading, spacing: Space.x3) {
            SectionHeader(hasPay ? "Before payday" : "Due in the next \(safe.days) days") {
                Button("All recurring") { state.destination = .recurring }.buttonStyle(.link)
            }
            if events.contains(where: { $0.kind == .pay && $0.date == today }) {
                Caption("Pay expected today is excluded from safe to spend until it posts.")
            }
            if events.isEmpty {
                Text("No bills are expected in this time.").font(.role(.body)).foregroundStyle(.textSecondary)
            } else {
                VStack(spacing: 0) {
                    Rule()
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, event in
                        HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
                            Text(day(event.date, weekday: true)).font(.role(.amount)).foregroundStyle(.textSecondary)
                                .frame(width: 92, alignment: .leading)
                            Text(event.name).lineLimit(1)
                            Spacer(minLength: Space.x2)
                            Text(event.kind == .pay ? "~+" + money(event.amount, currency, cents: true) : "~" + money(-event.amount, currency, cents: true)).font(.role(.amount))
                                .foregroundStyle(event.kind == .pay ? Color.gain : Color.text)
                        }
                        .font(.role(.body)).padding(.vertical, Space.x3).padding(.horizontal, event.kind == .pay ? Space.x2 : 0)
                        .background(event.kind == .pay ? Color.gainWash : Color.clear)
                        .accessibilityElement(children: .combine)
                        Rule()
                    }
                    if events.count > shown.count {
                        Text("And \(events.count - shown.count) more.").font(.role(.caption)).foregroundStyle(.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, Space.x2)
                    }
                }
            }
        }
        .accessibilityIdentifier("today-due")
    }

    // MARK: The last 30 days

    private func recent(_ report: TodayReport) -> some View {
        let trend = report.worthTrend
        let worthChange: Change? = trend.count > 1 && trend[trend.count - 2] > 0
            ? Change(amount: trend[trend.count - 1] - trend[trend.count - 2], fraction: (trend[trend.count - 1] - trend[trend.count - 2]) / trend[trend.count - 2],
                     period: "this month", currency: currency) : nil
        func against(_ now: Decimal, _ before: Decimal, risingIsGood: Bool) -> Change? {
            before > 0 ? Change(amount: now - before, fraction: (now - before) / before, period: "vs the 30 days before",
                                currency: currency, risingIsGood: risingIsGood) : nil
        }
        return VStack(alignment: .leading, spacing: Space.x3) {
            SectionHeader("The last 30 days")
            HStack(alignment: .top, spacing: Space.x3) {
                card(.netWorth, StatCard(label: state.snapshot.accounts.filter { $0.currency.uppercased() == currency }.count == 1 ? "Account balance" : "Reported balances", value: report.worth.map { money($0, currency) } ?? "—", change: worthChange, note: report.worth == nil ? "Missing balances" : "Latest balances",
                                         explanation: "Assets less debts, at each account’s latest balance",
                                         trend: trend.map { Optional($0) },
                                         trendTint: worthChange.map { Color.change($0.amount) } ?? .accent, identifier: "today-worth"))
                if let recent = report.recent {
                    card(.overview, StatCard(label: "Spending", value: money(recent.spentAfter, currency),
                                             change: against(recent.spentAfter, recent.spentBefore, risingIsGood: false),
                                             note: "Nothing to compare with yet",
                                             explanation: "Purchases after refunds, excluding transfers", identifier: "today-spending"))
                    card(.history, StatCard(label: "Income", value: money(recent.incomeAfter, currency),
                                            change: against(recent.incomeAfter, recent.incomeBefore, risingIsGood: true),
                                            note: "Nothing to compare with yet",
                                            explanation: "Posted inflows, excluding transfers between your accounts", identifier: "today-income"))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card(_ destination: Destination, _ card: StatCard) -> some View {
        Button { state.selectionDate = today; state.destination = destination } label: { card }
            .buttonStyle(.row).help("Open \(destination.rawValue)")
    }
}

private extension LedgerTransaction {
    func currencyCode(in snapshot: LedgerSnapshot) -> String? {
        snapshot.accounts.first { $0.id == accountID }?.currency.uppercased()
    }
}
