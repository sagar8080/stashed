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
    var worthHistory: [HistoryMonth] = []
    var recent: SpendingChange?
    var suggestions: [BudgetSuggestion] = []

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
    @State private var showingReserves = true
    @State private var cushionText = ""
    @State private var showingCushion = false
    @State private var arranging = false
    @State private var moment: Moment?
    @State private var width: CGFloat = 1000
    @State private var scroll = ScrollPosition()
    @Environment(\.colorScheme) private var scheme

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
        var bankStart: [String: Date]
    }

    private var calendar: Calendar { .current }
    private var today: Date { calendar.startOfDay(for: state.reference) }
    private var currency: String { state.currency }
    private var wide: Bool { width >= 860 }

    private var request: Request {
        Request(revision: state.ledgerRevision, currency: currency, day: today, records: state.records, decisions: state.reviewDecisions,
                saving: state.preferences.goals, budgets: state.preferences.budgets, accountID: accountID, horizon: horizon, trial: trial, bankStart: state.bankHistoryStart)
    }

    var body: some View {
        let query = request
        ScrollView {
            LazyVStack(alignment: .leading, spacing: PS.gap) {
                header
                if state.snapshot.accounts.isEmpty {
                    FirstAccountView(state: state, wide: wide)
                } else if let report {
                    LedgerHealthView(state: state)
                    lead(report)
                    if let moment, !state.feature(SeenMoments.self).seen.contains(moment.id) { MomentPanel(state: state, moment: moment) }
                    recap
                    ForEach(state.feature(HomeLayout.self).shown) { section($0, report) }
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
            let analytics = state.analytics, original = state.rawSnapshot, bills = state.activeBills, through = state.throughToday, reference = state.reference
            let problems = state.possibleProblems, uncategorized = state.reviewGroupCount
            let transfers = state.suggestedTransfers.count, recurring = state.recurringToReview.count
            guard var next = try? await state.screenReport(for: query, build: {
                try Self.load(query, analytics: analytics, original: original, bills: bills, through: through, reference: reference)
            }), !Task.isCancelled, state.reviewIsPrepared, query == request else { return }
            next.problems = problems
            next.uncategorized = uncategorized
            next.transfers = transfers
            next.recurring = recurring
            result = next
            loaded = query
            moment = state.nextMoment()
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

    nonisolated private static func load(_ query: Request, analytics: LedgerAnalytics, original: LedgerSnapshot, bills: [RecurringPayment],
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
        // Only a workspace without a budget is offered some.
        if !query.budgets.contains(where: { $0.isInCurrency(query.currency) }) { result.suggestions = analytics.suggestedBudgets(asOf: through) }
        result.worthHistory = PulseReport.history(analytics, original: original, through: through, bankStart: query.bankStart)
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
        ScreenHeader("Home", subtitle: state.reference.formatted(.dateTime.weekday(.wide).month(.wide).day())) {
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
            if !state.snapshot.accounts.isEmpty {
                Button { arranging = true } label: { Image(systemName: "rectangle.3.group") }
                    .help("Arrange Home").accessibilityLabel("Arrange Home").accessibilityIdentifier("today-arrange")
                    .popover(isPresented: $arranging, arrowEdge: .bottom) { ArrangeHome(state: state).environment(\.colorScheme, scheme) }
            }
        }
    }

    /// Last month, for the first week of a new one.
    @ViewBuilder private var recap: some View {
        if calendar.component(.day, from: state.reference) <= 7, let last = calendar.date(byAdding: .month, value: -1, to: state.reference),
           let recap = state.recap(of: last) {
            MonthReviewCard(recap: recap) { state.monthReview = ReviewedMonth(date: last) }
        }
    }

    @ViewBuilder private func section(_ section: HomeSection, _ report: TodayReport) -> some View {
        switch section {
        case .attention: lists(report).reportSurface()
        case .budgets: if !report.budgets.isEmpty { budgetStrip(report.budgets).reportSurface() }
        case .next:
            // Setting up comes before suggestions, and takes their place until it is done.
            if SetupPanel.steps(state, suggestions: report.suggestions).isEmpty { WorthALook(state: state) }
            else { SetupPanel(state: state, suggestions: report.suggestions) }
        case .worth: HomeWorth(history: report.worthHistory, currency: currency) { state.selectionDate = today; state.destination = .accounts }.reportSurface()
        case .month: TodayInsights(state: state, events: report.base?.events, wide: wide)
        case .recent: if report.recent != nil { recent(report).reportSurface() }
        }
    }

    // MARK: Safe to spend and the forecast

    @ViewBuilder private func lead(_ report: TodayReport) -> some View {
        if let safe = chosen(report), let forecast = report.forecast {
            let pay = safe.payName
            let chart = VStack(alignment: .leading, spacing: Space.x3) {
                SectionHeader("Balance forecast", note: accountName(safe.accountID)) {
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
                    .padding(.top, Space.x4).id(safe.accountID)
            }
            Group {
                if wide {
                    HStack(alignment: .top, spacing: Space.x10) {
                        safeColumn(safe, pay: pay).frame(width: min(400, max(320, width * 0.32)))
                        chart
                    }.fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: Space.x8) { safeColumn(safe, pay: pay); chart }
                }
            }.leadSurface()
        } else {
            EmptyMessage(symbol: "calendar.badge.clock", title: "No forecast yet",
                         detail: "Safe to spend needs a checking or savings account with a balance from the last \(CashForecaster.oldestBalance) days and 13 weeks of transactions before it.")
                .reportSurface()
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
                    MoneyFigure((estimate ? "~" : "") + money(abs(safe.available), currency), .display)
                        .foregroundStyle(short ? Color.loss : Color.text)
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
            Spacer(minLength: 0)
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
                .popover(isPresented: $showingCushion, arrowEdge: .bottom) { cushionForm.environment(\.colorScheme, scheme) }
                if safe.setAside > 0 {
                    Button("Savings goals") { state.destination = .savings }.buttonStyle(TextLink())
                }
            }
            .padding(.top, Space.x1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func budgetStrip(_ budgets: [BudgetSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            SectionHeader(today.formatted(.dateTime.month(.wide)) + " budgets") {
                Button("All budgets") { openBudget(nil) }.buttonStyle(TextLink())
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
            Text("Safe to spend stops short of this amount.")
                .font(.role(.body)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            TextField("Amount (\(currency))", text: $cushionText).textFieldStyle(.roundedBorder).accessibilityIdentifier("today-cushion-amount")
                .onSubmit(saveCushion)
            HStack {
                Button("No cushion") { applyCushion(0) }
                Spacer()
                Button("Save", action: saveCushion).buttonStyle(PulseAction(primary: true)).disabled(amount(cushionText) == nil)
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
            Text("A preview. Your records don’t change.")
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
                Button("Show", action: saveTrial).buttonStyle(PulseAction(primary: true)).disabled(amount(trialText) == nil)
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
            SectionHeader("Needs attention") {
                if report.reviewCount > 0 {
                    Button("Show all \(report.reviewCount)") { state.destination = .review }
                        .buttonStyle(TextLink()).accessibilityIdentifier("today-review-all")
                }
            }
            if report.reviewCount == 0 {
                EmptyMessage(symbol: "checkmark.circle", title: "Nothing to review",
                             detail: "Late bills, overdue refunds, renewals and transactions without a category are listed here.")
            } else {
                VStack(spacing: 0) {
                    Rule()
                    ForEach(shown) { problem in
                        VStack(spacing: 0) { problemRow(problem); Rule() }
                            .transition(.asymmetric(insertion: .opacity, removal: .move(edge: .trailing).combined(with: .opacity)))
                    }
                    if report.problems.count > shown.count {
                        countRow("More", "ellipsis.circle", AppState.count(report.problems.count - shown.count, "more finding"))
                    }
                    if report.uncategorized > 0 {
                        countRow("Categories", "tag.fill", AppState.count(report.uncategorized, "merchant") + (report.uncategorized == 1 ? " needs" : " need") + " a category")
                    }
                    if report.transfers > 0 {
                        countRow("Transfers", "arrow.left.arrow.right", AppState.count(report.transfers, "possible transfer") + " between your accounts")
                    }
                    if report.recurring > 0 {
                        countRow("Recurring", "calendar", AppState.count(report.recurring, "repeating charge") + " to confirm")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("today-review")
    }

    private func problemRow(_ problem: PossibleProblem) -> some View {
        let kind = problem.label
        let row = problem.evidence.first
        let estimate = [.billLate, .renewalDue].contains(problem.kind)
        return AttentionRow(kind.text, title: problem.subject, brief: problem.brief, info: problem.detail,
                            amount: row.map { (estimate ? "~" : "") + money(abs($0.amount), $0.currencyCode(in: state.snapshot) ?? currency, cents: true) },
                            urgent: kind.urgent, category: row?.category) {
            if let row { Button("Show") { state.openLedger(transaction: row) }.accessibilityLabel("Show charges") }
            AlertChoices(mute: problem.mute.name) { state.announce(state.setAside(problem)) }
                snooze: { state.announce(state.snooze(problem, days: $0)) }
                silence: { state.announce(state.mute(problem)) }
        }
    }

    private func countRow(_ label: String, _ symbol: String, _ title: String) -> some View {
        VStack(spacing: 0) {
            AttentionRow(label, title: title, symbol: symbol) { Button("Review") { state.destination = .review } }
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
                Button("All recurring") { state.destination = .recurring }.buttonStyle(TextLink())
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
        func against(_ now: Decimal, _ before: Decimal, risingIsGood: Bool) -> Change? {
            before > 0 ? Change(amount: now - before, fraction: (now - before) / before, period: "vs the 30 days before",
                                currency: currency, risingIsGood: risingIsGood) : nil
        }
        return VStack(alignment: .leading, spacing: Space.x3) {
            SectionHeader("The last 30 days")
            HStack(alignment: .top, spacing: Space.x3) {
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

extension PossibleProblem {
    /// One word for its kind, and whether it can't wait.
    var label: (text: String, urgent: Bool) {
        switch kind {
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
}

private extension LedgerTransaction {
    func currencyCode(in snapshot: LedgerSnapshot) -> String? {
        snapshot.accounts.first { $0.id == accountID }?.currency.uppercased()
    }
}
