#if DEBUG
import AppKit
import FinanceCore
import FinanceServices
import FinanceIntelligence
import FinanceStorage
import Foundation
import LocalAuthentication

/// Local, explicitly requested diagnostic. No ledger rows, balances, source IDs,
/// exception descriptions or comparison data can reach the output channel.
enum PersonalLedgerVerification {
    /// Only emits a fixed verdict. This check runs after a normal, authenticated
    /// sync. No connection setup, model request, refresh or authentication here.
    @MainActor static func reportPay(_ state: AppState) async {
        guard let date = requestedPayday, state.personalReady, let store = state.store, let directory = state.plaid else { return }
        let generation = state.session, revision = state.ledgerRevision, connected = state.bankHistoryStart
        let verdict: String
        do {
            verdict = try await AppState.background {
                let raw = try store.snapshot()
                let journal = EconomicLedger(snapshot: raw, overlay: try store.overlay())
                let snapshot = journal.presented.snapshot, calendar = Calendar.current
                guard let day = calendar.dateInterval(of: .day, for: date),
                      let month = calendar.dateInterval(of: .month, for: date) else { return "invalid-date" }
                var keys = Set<FinanceCore.TransactionKey>(), stale = false, pending = false
                let prior = LedgerSnapshot(accounts: raw.accounts, transactions: raw.transactions.filter { $0.date < day.start })
                let streams = PaydayForecaster.income(in: prior, asOf: day.start)
                var foundExpectedBank = false
                for bank in directory.banks where bank.connected {
                    let mapped = try store.plaidMapping(linkID: bank.source)
                    let expected = streams.contains { stream in
                        mapped.values.contains(stream.accountID) && abs(stream.nextDate.timeIntervalSince(day.start)) < 3 * 86400
                    }
                    keys.formUnion(try store.mappedPlaidKeys(linkID: bank.source))
                    if expected {
                        foundExpectedBank = true
                        let receipt = try store.plaidReceipt(linkID: bank.source)
                        stale = stale || receipt?.statusKnown != true || (receipt?.bankSuccess ?? .distantPast) < day.start
                        pending = pending || receipt?.pending.contains { day.start <= $0.date && $0.date < day.end } == true
                    }
                }
                let posted = raw.transactions.filter {
                    $0.date >= day.start && $0.date < day.end && $0.amount > 0 && !$0.isPending && keys.contains($0.ledgerKey)
                }
                let matches = posted.filter { row in
                    let payroll = SpendingCategory.isPaycheck(row.category)
                    let history = streams.contains { stream in
                        stream.accountID == row.accountID && stream.evidence.contains { $0.merchantMatchKey == row.merchantMatchKey }
                    }
                    return payroll || history
                }
                guard matches.count == 1, let row = matches.first else {
                    if !matches.isEmpty { return "multiple-pay-candidates" }
                    if !posted.isEmpty { return "credit-needs-identification" }
                    if pending { return "pending-candidate" }
                    return !foundExpectedBank ? "no-identified-pay-source" : stale ? "bank-check-older-or-unknown" : "missing-from-feed"
                }
                if journal.presented.hidden.contains(where: { $0.ledgerKey == row.ledgerKey }) { return "hidden" }
                let visible = snapshot.transactions.filter { $0.ledgerKey == row.ledgerKey }
                guard let account = snapshot.accounts.first(where: { $0.id == row.accountID }),
                      visible.count == 1, let income = visible.first, income.amount == row.amount,
                      income.contributesToEarningsOrSpending, CashTotals.isIncome(income) else { return "classification-review" }
                let currency = account.currency.uppercased()
                let end = calendar.dateInterval(of: .day, for: Date())!.end.previousLedgerInstant
                let report = journal.report(.init(currency: currency, through: end, interval: month))
                let overview = OverviewReport(snapshot: snapshot, currency: currency, ending: end, calendar: calendar,
                                              allTime: true, hidden: journal.presented.hidden, journal: journal,
                                              raw: raw, connectedSince: connected)
                guard let flow = overview.lifetime else { return "missing-overview" }
                for current in [flow, report.flow] {
                    let entries = current.transactions(for: .income) + current.transactions(for: .reversals)
                    guard entries.filter({ $0.ledgerKey == row.ledgerKey }).count == 1,
                          current.netIncome - entries.filter({ $0.ledgerKey != row.ledgerKey }).reduce(Decimal.zero, { $0 + $1.amount }) == row.amount
                    else { return "income-mismatch" }
                }
                let summary = LedgerAnalytics(snapshot: snapshot, currency: currency, calendar: calendar).month(containing: date, through: end)
                let book = AssistantBook(snapshot: snapshot, currency: currency, accounts: snapshot.accounts.map {
                    .init(id: $0.id, name: $0.name, kind: $0.kind.rawValue)
                }, categories: [], recurring: [], today: Date(), hidden: journal.presented.hidden)
                let label = String(format: "%04d-%02d", calendar.component(.year, from: date), calendar.component(.month, from: date))
                let answer = await book.totals(.init(measure: .income, from: label, to: label), by: .none)
                guard summary.income == report.flow.netIncome, let cells = answer.table?.rows.first,
                      cells.contains(.money(summary.income)) else { return "reports-disagree" }
                return "posted-once-income-reconciled"
            }
        } catch { return }
        guard state.personalReady, generation == state.session, revision == state.ledgerRevision, !Task.isCancelled else { return }
        FileHandle.standardOutput.write(Data(("STASHED_PAY " + verdict + "\n").utf8))
    }

    static var requestedPayday: Date? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-verifyPostedPay"), args.indices.contains(index + 1) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: args[index + 1])
    }

    @MainActor static func run() async {
        NSApplication.shared.activate()
        let context = LAContext()
        // End an unattended diagnostic even if macOS never presents its sheet.
        let timeout = Task { @MainActor in
            try await Task.sleep(for: .seconds(75))
            context.invalidate()
        }
        defer { timeout.cancel() }
        let status: String
        do {
            guard try await AppState.authenticateUnlock(context) else {
                throw LAError(.authenticationFailed)
            }
            context.interactionNotAllowed = true
            let auth = OwnerAuthentication(context)
            status = try await AppState.background {
                let copy = try LedgerVault.standard().checkingCopy(authentication: auth)
                defer { copy.close() }
                if let index = CommandLine.arguments.firstIndex(of: "-incomeYear"),
                   CommandLine.arguments.indices.contains(index + 1),
                   let year = Int(CommandLine.arguments[index + 1]) {
                    return try verifyIncome(copy.snapshot(), edits: copy.overlay(), year: year)
                }
                let banks = try PlaidWorkspace.load(copy)
                let result = try verify(copy.snapshot(), edits: copy.overlay(), connectedSince: banks.bankHistoryStart)
                guard result.hasPrefix("passed"), let directory = banks.directory else { return result }
                let connected = directory.banks.filter(\.connected)
                var status = result
                if connected.contains(where: { !$0.historyComplete }) { status += "-history-pending" }
                if connected.contains(where: { $0.manualSyncRequired == true }) { status += "-action-required" }
                if connected.contains(where: { $0.needsCatchUp }) && directory.automaticReads == false { status += "-manual-refresh" }
                if connected.contains(where: { $0.needsCategoryRefresh }) { status += "-categories-pending" }
                return status
            }
        } catch is LAError { status = "authentication-unavailable" }
        catch { status = "could-not-verify" }
        context.invalidate()
        print("STASHED_VERIFICATION " + status)
        exit(status.hasPrefix("passed") ? 0 : 1)
    }

    /// Compare monthly reports with the individual signed income postings. Report only fixed
    /// verdicts. A payroll hint outside income calls for review, never an automatic deposit.
    static func verifyIncome(_ raw: LedgerSnapshot, edits: LedgerOverlay, year: Int,
                             today: Date = Date(), calendar: Calendar = .current) -> String {
        guard (1900...9999).contains(year),
              let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let yearEnd = calendar.date(byAdding: .year, value: 1, to: start),
              let dayEnd = calendar.dateInterval(of: .day, for: today)?.end, start < dayEnd else { return "invalid-year" }
        let end = min(dayEnd, yearEnd).previousLedgerInstant
        let journal = EconomicLedger(snapshot: raw, overlay: edits, calendar: calendar)
        let snapshot = journal.presented.snapshot
        let posted = snapshot.transactions.filter { !$0.isPending && $0.date >= start && $0.date <= end }
        guard !posted.isEmpty else { return "no-activity" }
        let income = posted.filter { $0.economicKind == .income }
        var cursor = end, flags = Set<String>()
        while cursor >= start {
            for currency in Set(snapshot.accounts.map { $0.currency.uppercased() }) {
                let ids = Set(snapshot.accounts.filter { $0.currency.uppercased() == currency }.map(\.id))
                let report = OverviewReport(snapshot: snapshot, currency: currency, ending: cursor,
                                            calendar: calendar, journal: journal)
                let analytics = LedgerAnalytics(snapshot: snapshot, currency: currency, calendar: calendar)
                let periods = PulseReport.periods(analytics, end: cursor, evidence: [], calendarMonths: true, length: report.months.count)
                for period in periods where period.id >= start {
                    guard let month = calendar.dateInterval(of: .month, for: period.id),
                          let flow = report.cashFlows[month.start] else { return "missing-month" }
                    let rows = income.filter { ids.contains($0.accountID) && month.start <= $0.date && $0.date < month.end }
                    let expected = rows.reduce(Decimal.zero) { $0 + $1.amount }
                    let entries = flow.transactions.filter(CashTotals.isIncome)
                    guard entries.count == rows.count, Set(entries.map(TransactionKey.init)) == Set(rows.map(TransactionKey.init)),
                          period.entries(0).count == rows.count, period.flow.netIncome == expected,
                          flow.netIncome == expected, analytics.month(containing: period.id, through: end).income == expected
                    else { return "income-mismatch" }
                }
            }
            guard let month = calendar.dateInterval(of: .month, for: cursor),
                  let first = calendar.date(byAdding: .month, value: -5, to: month.start) else { return "invalid-month" }
            cursor = first.previousLedgerInstant
        }
        let included = Set(income.map(\.ledgerKey))
        let visible = Dictionary(grouping: posted, by: \.ledgerKey)
        let paySources = Set(raw.transactions.filter {
            included.contains($0.ledgerKey) && SpendingCategory.isPaycheck($0.category)
        }.map(\.merchantMatchKey))
        for row in raw.transactions where row.amount > 0 && !row.isPending && row.date >= start && row.date <= end {
            let key = row.ledgerKey
            guard !included.contains(key) else { continue }
            let category = SpendingCategory.key(row.category)
            let hint = MerchantCategorizer.category(merchant: row.merchant, amount: row.amount)
            guard SpendingCategory.isPaycheck(category) || hint == "Paycheck" ||
                  (!row.merchantMatchKey.isEmpty && paySources.contains(row.merchantMatchKey)) else { continue }
            if visible[key] == nil { flags.insert("hidden-or-excluded") }
            else if edits.edits[key]?.category != nil || edits.evidence.overrides[key] != nil { flags.insert("user-rule") }
            else if visible[key]?.first?.isMovement == true { flags.insert("movement") }
            else if visible[key]?.first?.economicKind == .expense { flags.insert("expense") }
            else { flags.insert("unresolved") }
        }
        if income.isEmpty { flags.insert("no-income") }
        if !journal.invalidSources.isEmpty { flags.insert("invalid-source") }
        return flags.isEmpty ? "passed-income" : "review-income-" + flags.sorted().joined(separator: "-")
    }

    static func verify(_ raw: LedgerSnapshot, edits: LedgerOverlay, connectedSince: [String: Date] = [:]) -> String {
        let journal = EconomicLedger(snapshot: raw, overlay: edits)
        let snapshot = journal.presented.snapshot
        let calendar = Calendar.current
        let end = calendar.dateInterval(of: .day, for: Date())!.end.previousLedgerInstant
        guard !snapshot.accounts.isEmpty, !snapshot.transactions.isEmpty else { return "no-activity" }
        guard journal.invalidSources.isEmpty, journal.events.allSatisfy(\.balances) else { return "invalid-source-or-event" }
        let ids = Set(snapshot.accounts.map(\.id))
        let expected = raw.transactions.filter { ids.contains($0.accountID) && !$0.isPending && edits.edits[$0.ledgerKey]?.isHidden != true }
        var bySource = [FinanceCore.TransactionKey: Decimal]()
        for event in journal.events {
            for posting in event.postings {
                if case .account = posting.role { bySource[posting.source, default: 0] += posting.amount }
            }
        }
        guard expected.count == bySource.count, expected.allSatisfy({ bySource[$0.ledgerKey] == $0.amount }) else {
            return "source-mismatch"
        }
        var partial = false, discrepancy = false, unresolved = false, missingPeers = false
        var noOpposite = false, suggestions = false, allWithoutOpposite = true
        var hasOther = false, needsCategory = false, estimatedTrend = false, multiple = false
        let masked = Set(raw.transactions.filter(edits.isPrivate).map { $0.ledgerKey })
        guard (snapshot.transactions + journal.presented.hidden + journal.events.flatMap(\.observed)).allSatisfy({
            !masked.contains($0.ledgerKey) || ($0.merchant == LedgerOverlay.privateLabel && $0.note == nil)
        }) else { return "privacy-mismatch" }
        for currency in Set(snapshot.accounts.map { $0.currency.uppercased() }) {
            let report = journal.report(.init(currency: currency, through: end))
            let overview = OverviewReport(snapshot: snapshot, currency: currency, ending: end,
                                          calendar: calendar, allTime: true, hidden: journal.presented.hidden, journal: journal,
                                          raw: raw, connectedSince: connectedSince)
            var source = raw
            source.accounts = source.accounts.filter { ids.contains($0.id) }
            let journey = BalanceJourney(snapshot: source, currency: currency, through: end,
                                         connectedSince: connectedSince, calendar: calendar)
            let displayed = overview.trend.filter { $0.displayBalance != nil }
            for point in displayed {
                guard journey.total(in: point.date) == point.displayBalance,
                      point.isEstimated == !journey.estimatedIDs(in: point.date).isEmpty else { return "chart-mismatch" }
            }
            multiple = multiple || displayed.count > 1
            estimatedTrend = estimatedTrend || displayed.contains(where: \.isEstimated)
            let audit = report.reconciliation
            guard audit.postingDifference == 0, audit.flowDifference == 0, audit.unbalancedEventCount == 0,
                  audit.invalidCurrencyCount == 0, audit.invalidRecordCount == 0 else { return "journal-mismatch" }
            if audit.invalidAmountCount != 0 || !audit.balanceMismatches.isEmpty { discrepancy = true }
            let flow = report.flow
            hasOther = hasOther || flow.categories.contains { ["other", "others"].contains(SpendingCategory.key($0.category)) }
            needsCategory = needsCategory || flow.categories.contains { LocalSpendingCategory.needsDetail($0.category) }
            unresolved = unresolved || !report.unresolved.isEmpty
            missingPeers = missingPeers || !report.missingPeers.isEmpty
            noOpposite = noOpposite || report.withoutOpposite > 0
            allWithoutOpposite = allWithoutOpposite && report.withoutOpposite == report.missingPeers.count
            suggestions = suggestions || report.transferSuggestions > 0
            let accounts = Set(snapshot.accounts.filter { $0.currency.uppercased() == currency }.map(\.id))
            let posted = expected.filter { accounts.contains($0.accountID) && $0.date <= end }
            guard flow.netActivity == posted.reduce(Decimal.zero, { $0 + $1.amount }),
                  overview.lifetime == flow, overview.balanceHistory.last?.amount == report.balances.closing,
                  flow.netSavings + flow.netTransfers + flow.excluded.reduce(Decimal.zero, { $0 + $1.amount }) == flow.netActivity
            else { return "overview-mismatch" }
            let branches = flow.operatingBranches
            let incoming = branches.sources.reduce(Decimal.zero) { $0 + abs(flow.amount(for: $1)) }
            let outgoing = branches.uses.reduce(Decimal.zero) { $0 + abs(flow.amount(for: $1)) }
            let movement = TransferBreakdown(flow: flow, accounts: [:])
            guard incoming == outgoing, movement.net == flow.netTransfers,
                  movement.unpaired.reduce(Decimal.zero, { $0 + $1.amount }) == flow.netTransfers,
                  flow.categories.allSatisfy({ category in
                flow.transactions(for: .category(category.category)).reduce(Decimal.zero) { $0 - $1.amount } == category.amount
            }), report.routes.reduce(Decimal.zero, { $0 + abs($1.observed[0].amount) }) == report.grossMovement
            else { return "diagram-mismatch" }
            let analytics = LedgerAnalytics(journal: journal, currency: currency, calendar: calendar)
            let months = Set(posted.compactMap { calendar.dateInterval(of: .month, for: $0.date)?.start })
            let summaries = months.map { analytics.month(containing: $0, through: end) }
            guard summaries.reduce(Decimal.zero, { $0 + $1.income }) == flow.netIncome,
                  summaries.reduce(Decimal.zero, { $0 + $1.expenses }) == flow.netSpending else { return "month-mismatch" }
            partial = partial || report.partial
            discrepancy = discrepancy || report.balances.mismatchCount > 0
        }
        var status = "passed-arithmetic"
        if !connectedSince.isEmpty {
            status += multiple ? "-balance-trend" : "-snapshot-only"
            if estimatedTrend { status += "-estimated-history" }
        }
        if partial { status += "-partial-coverage" }
        if discrepancy { status += "-balance-discrepancies" }
        if unresolved { status += "-unresolved-entries" }
        if missingPeers { status += "-unpaired-movements" }
        if noOpposite { status += allWithoutOpposite ? "-no-opposites" : "-some-absent" }
        if suggestions { status += "-possible-pairs" }
        if hasOther { status += "-other-present" }
        if needsCategory { status += "-unclassified-spending" }
        if !edits.localCategories.isEmpty && raw.transactions.contains(where: { edits.localCategory(for: $0) != nil }) {
            status += "-local-estimates"
        }
        return status
    }
}
#endif
