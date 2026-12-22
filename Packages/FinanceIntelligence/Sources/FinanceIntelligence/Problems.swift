import Foundation
import FinanceCore

/// Something in the ledger worth a second look. Found by rules on the Mac, worded as possible,
/// never as fraud, and backed by the rows that raised it.
public struct PossibleProblem: Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case duplicate, trialEnded, unusualCharge, fees
        /// From `ScheduleWatch` and `RefundTracker`.
        case billLate, chargeStopped, renewalDue, refundOverdue
        /// From `SubscriptionWatch`.
        case chargedAfterCancel
    }

    /// Stable while the evidence is the same, so a "Not a problem" decision sticks.
    public let id: String
    public let kind: Kind
    public let title: String
    /// Who or what it is about: a merchant's name, or "Fees and interest".
    public let subject: String
    /// The reason in a few words, for a row. `detail` holds the whole explanation.
    public let brief: String
    public let detail: String
    /// Newest first.
    public let evidence: [LedgerTransaction]
    /// For a finding about a recurring charge, its `RecurringPayment.id`.
    public let recurringID: String?

    public var date: Date { evidence.first?.date ?? .distantPast }

    /// What turning off alerts like this one covers, and how to say it. An unusual first charge
    /// can't happen twice at one merchant, so that one covers its category.
    public var mute: (key: String, name: String) {
        switch kind {
        case .fees: ("fees", "fees and interest")
        case .unusualCharge:
            ("unusualCharge|" + SpendingCategory.key(evidence.first?.category ?? ""), "unusual " + (evidence.first?.category ?? "") + " charges")
        case .duplicate, .trialEnded, .billLate, .chargeStopped, .renewalDue, .refundOverdue, .chargedAfterCancel:
            (kind.rawValue + "|" + (evidence.first?.merchantMatchKey ?? subject), Self.alertName(kind) + " from " + subject)
        }
    }

    private static func alertName(_ kind: Kind) -> String {
        switch kind {
        case .duplicate: "possible duplicates"
        case .trialEnded: "ended trials"
        case .billLate: "late charges"
        case .chargeStopped: "stopped charges"
        case .renewalDue: "renewals"
        case .refundOverdue: "overdue refunds"
        case .chargedAfterCancel: "charges after cancelling"
        case .fees, .unusualCharge: "alerts"
        }
    }

    init(id: String, kind: Kind, title: String, subject: String, brief: String, detail: String, evidence: [LedgerTransaction], recurringID: String? = nil) {
        self.subject = subject
        self.brief = brief
        self.recurringID = recurringID
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.evidence = evidence.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }
}

/// Local rules for charges people usually want to know about. Each looks only at posted rows,
/// skips transfers, and reports what it found in the last `days` days.
public enum ProblemFinder {
    public static func find(in snapshot: LedgerSnapshot, recurring: [RecurringPayment], asOf: Date,
                            calendar: Calendar = .current, days: Int = 60) -> [PossibleProblem] {
        let currencies = Dictionary(snapshot.accounts.map { ($0.id, $0.currency.uppercased()) }, uniquingKeysWith: { first, _ in first })
        let names = Dictionary(snapshot.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let rows = snapshot.transactions.filter {
            !$0.isPending && $0.transferPeer == nil && $0.contributesToEarningsOrSpending && $0.date <= asOf
        }
        let start = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: asOf)) ?? asOf
        let context = Context(rows: rows, start: start, calendar: calendar, currencies: currencies, accountNames: names,
                              recurring: Set(recurring.map { Series(accountID: $0.accountID, merchantKey: $0.merchantKey) }))
        let found = duplicates(context) + trials(context) + unusual(context) + fees(context)
        return found.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    struct Series: Hashable {
        let accountID: String
        let merchantKey: String
    }

    struct Context {
        let rows: [LedgerTransaction]
        let start: Date
        let calendar: Calendar
        let currencies: [String: String]
        let accountNames: [String: String]
        let recurring: Set<Series>

        func money(_ amount: Decimal, _ row: LedgerTransaction) -> String {
            amount.formatted(.currency(code: currencies[row.accountID] ?? "USD"))
        }

        func day(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }

        func days(from a: Date, to b: Date) -> Int {
            calendar.dateComponents([.day], from: calendar.startOfDay(for: a), to: calendar.startOfDay(for: b)).day ?? 0
        }

        func isRecurring(_ row: LedgerTransaction) -> Bool {
            recurring.contains(Series(accountID: row.accountID, merchantKey: row.merchantMatchKey))
        }
    }

    static func rowID(_ row: LedgerTransaction) -> String { "\(row.accountID.utf8.count):\(row.accountID)\(row.id)" }

    // MARK: Possible duplicates

    /// The same amount from the same merchant on the same account within two days, when that
    /// isn't a habit (the same price on four or more days, like a daily coffee), a known recurring
    /// charge, or already refunded.
    static func duplicates(_ context: Context) -> [PossibleProblem] {
        struct Charge: Hashable {
            let accountID: String
            let merchantKey: String
            let amount: Decimal
        }
        let outflows = context.rows.filter { $0.amount < 0 && $0.splitParentID == nil }
        let byCharge = Dictionary(grouping: outflows) { Charge(accountID: $0.accountID, merchantKey: $0.merchantMatchKey, amount: $0.amount) }
        let refunds = Dictionary(grouping: context.rows.filter { $0.amount > 0 }) {
            Charge(accountID: $0.accountID, merchantKey: $0.merchantMatchKey, amount: -$0.amount)
        }
        var found: [PossibleProblem] = []
        for (charge, group) in byCharge where group.count >= 2 {
            guard let first = group.first, !context.isRecurring(first) else { continue }
            let distinctDays = Set(group.map { context.calendar.startOfDay(for: $0.date) })
            guard distinctDays.count < 4 else { continue }
            let sorted = group.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
            // Charges within two days of the one before are one run: three identical charges are one
            // finding about three charges, not two findings about two.
            var runs: [[LedgerTransaction]] = []
            for row in sorted {
                if let last = runs.last?.last, context.days(from: last.date, to: row.date) <= 2 { runs[runs.count - 1].append(row) }
                else { runs.append([row]) }
            }
            for run in runs where run.count >= 2 {
                guard let earlier = run.first, let later = run.last, later.date >= context.start else { continue }
                let refunded = refunds[charge]?.filter { $0.date >= earlier.date && context.days(from: later.date, to: $0.date) <= 30 }.count ?? 0
                // Each refund answers one of the extra charges.
                guard refunded < run.count - 1 else { continue }
                let name = MerchantName.display(later.merchant)
                let account = context.accountNames[later.accountID] ?? "one account"
                let gap = context.days(from: earlier.date, to: later.date)
                let when = gap == 0 ? "on the same day" : gap == 1 ? "a day apart" : "within \(gap) days"
                let count = run.count == 2 ? "Two" : run.count == 3 ? "Three" : "\(run.count)"
                found.append(PossibleProblem(
                    id: "duplicate|" + run.map(rowID).joined(separator: "|"), kind: .duplicate, title: "Possible duplicate charge",
                    subject: name, brief: "\(count) charges of \(context.money(-charge.amount, later)), \(when)",
                    detail: "\(count) charges of \(context.money(-charge.amount, later)) from \(name) on \(account), \(when). If you paid once, the bank may have charged \(run.count == 2 ? "twice" : "more than once").",
                    evidence: run))
            }
        }
        return found
    }

    // MARK: Trials that turned paid

    /// A charge of up to 1 in the account's currency, then the merchant's first larger charge on
    /// that account 7 to 31 days later.
    static func trials(_ context: Context) -> [PossibleProblem] {
        let outflows = context.rows.filter { $0.amount <= 0 && $0.splitParentID == nil }
        let bySeries = Dictionary(grouping: outflows) { Series(accountID: $0.accountID, merchantKey: $0.merchantMatchKey) }
        var found: [PossibleProblem] = []
        for (_, group) in bySeries {
            let sorted = group.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
            guard let paid = sorted.first(where: { $0.amount < -1 }), paid.date >= context.start,
                  let trial = sorted.last(where: { $0.amount >= -1 && $0.date < paid.date }) else { continue }
            let gap = context.days(from: trial.date, to: paid.date)
            guard (7...31).contains(gap) else { continue }
            let name = MerchantName.display(paid.merchant)
            found.append(PossibleProblem(
                id: "trial|" + rowID(paid), kind: .trialEnded, title: "Possible trial that turned paid",
                subject: name, brief: "\(context.money(-trial.amount, trial)), then \(context.money(-paid.amount, paid)) \(gap) days later",
                detail: "\(name) charged \(context.money(-trial.amount, trial)) on \(context.day(trial.date)), then \(context.money(-paid.amount, paid)) on \(context.day(paid.date)). If you meant to cancel, it may still be running.",
                evidence: [trial, paid]))
        }
        return found
    }

    // MARK: Unusual charges

    /// A merchant's first charge that is at least three times the median charge in its category,
    /// once that category has five earlier charges. Small amounts are left alone.
    static func unusual(_ context: Context) -> [PossibleProblem] {
        let outflows = context.rows.filter {
            $0.amount < 0 && !["uncategorized", "unassigned", ""].contains(SpendingCategory.key($0.category))
        }.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        var seenMerchants = Set<String>()
        var byCategory: [String: [Decimal]] = [:]
        var found: [PossibleProblem] = []
        for row in outflows {
            let merchant = row.merchantMatchKey
            let category = SpendingCategory.key(row.category) + "|" + (context.currencies[row.accountID] ?? "")
            let earlier = byCategory[category, default: []]
            defer {
                seenMerchants.insert(merchant)
                byCategory[category, default: []].append(-row.amount)
            }
            guard row.date >= context.start, !seenMerchants.contains(merchant), !context.isRecurring(row),
                  earlier.count >= 5 else { continue }
            let typical = median(earlier)
            let amount = -row.amount
            guard amount >= 50, typical > 0, amount >= typical * 3 else { continue }
            let times = NSDecimalNumber(decimal: amount / typical).doubleValue.rounded()
            found.append(PossibleProblem(
                id: "unusual|" + rowID(row), kind: .unusualCharge, title: "Unusual first charge",
                subject: MerchantName.display(row.merchant), brief: "First charge, ~\(Int(times))× your usual \(row.category)",
                detail: "The first charge from \(MerchantName.display(row.merchant)), \(context.money(amount, row)), is about \(Int(times)) times your usual \(row.category) charge of \(context.money(typical, row)).",
                evidence: [row]))
        }
        return found
    }

    static func median(_ values: [Decimal]) -> Decimal {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    // MARK: Fees and interest

    static let feeCategories: Set<String> = ["fees", "fee", "bank fees", "fees & charges", "service charges", "interest", "interest charge", "interest charges", "finance charge"]
    static let feePattern = #"\b(FEE|FEES|INTEREST CHARGED?|FINANCE CHARGE|OVERDRAFT|NSF|LATE CHARGE|SERVICE CHARGE)\b"#

    /// Fees and interest charged each month, one finding per month and currency.
    static func fees(_ context: Context) -> [PossibleProblem] {
        // From the first of the month the window opens in, so a month is never reported in part; and fees
        // given back come off, so a waived fee is not reported as one to ask about.
        let opening = context.calendar.dateInterval(of: .month, for: context.start)?.start ?? context.start
        let charges = context.rows.filter { row in
            row.amount != 0 && row.date >= opening &&
                (feeCategories.contains(SpendingCategory.key(row.category)) ||
                 row.merchant.uppercased().range(of: feePattern, options: .regularExpression) != nil)
        }
        let byMonth = Dictionary(grouping: charges) { row in
            let month = context.calendar.dateComponents([.year, .month], from: row.date)
            return String(format: "%04d-%02d", month.year ?? 0, month.month ?? 0) + "|" + (context.currencies[row.accountID] ?? "")
        }
        return byMonth.compactMap { key, rows in
            let debits = rows.filter { $0.amount < 0 }
            guard let newest = debits.max(by: { $0.date < $1.date }) else { return nil }
            let total = rows.reduce(Decimal.zero) { $0 - $1.amount }
            guard total > 0 else { return nil }
            let back = rows.filter { $0.amount > 0 }.reduce(Decimal.zero) { $0 + $1.amount }
            let month = newest.date.formatted(.dateTime.month(.wide))
            let count = debits.count == 1 ? "1 charge" : "\(debits.count) charges"
            // The count is part of the ID, so a new fee in a month already looked at shows again.
            return PossibleProblem(id: "fees|\(key)|\(debits.count)", kind: .fees, title: "Fees and interest in \(month)",
                                   subject: "Fees and interest", brief: "\(context.money(total, newest)) in \(month), \(count)",
                                   detail: "\(context.money(total, newest)) across \(count)\(back > 0 ? ", after \(context.money(back, newest)) given back" : ""). Banks sometimes waive a fee when asked.",
                                   evidence: rows)
        }
    }
}
