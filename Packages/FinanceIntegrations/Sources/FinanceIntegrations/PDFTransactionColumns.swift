import Foundation

extension CardPDF {
    /// The sale date can be outside the billing cycle. Track the posting column
    /// independently of money columns, even when OCR groups the header in one box.
    struct PostingDates {
        private var useSecond = false
        private(set) var referenceAndAccount = false
        private static let saleThenPosted = try! NSRegularExpression(
            pattern: #"\b(?:(?:trans(?:action)?|purchase|sale) date|date of (?:transaction|purchase))\b.*\b(?:(?:post(?:ing|ed)?|effective) date|date posted)\b"#)

        mutating func readHeader(_ key: String, previous: String?) {
            // Stacked labels are read by baseline in the native text layer.
            // "Transaction  Posting  Reference  Account" sits above two "Date" cells.
            let stacked = key.hasPrefix("date date description ") && previous?.hasPrefix("transaction posting") == true
            useSecond = stacked || CardPDF.groups(Self.saleThenPosted, in: key) != nil
            referenceAndAccount = (stacked && previous?.hasSuffix("reference account") == true &&
                                   key.contains("number number amount")) ||
                                   key.contains("description reference number account number amount")
        }

        func description(_ value: String) -> String {
            guard referenceAndAccount,
                  let suffix = value.range(of: #"\s+[A-Za-z0-9]{4}\s+[0-9]{4}$"#, options: .regularExpression),
                  suffix.lowerBound != value.startIndex else { return value }
            return String(value[..<suffix.lowerBound])
        }

        func stamp(_ fields: [String]) -> String {
            useSecond && !fields[2].isEmpty ? fields[2] : fields[1]
        }
    }

    /// Match printed amounts to the column above them. Two-column exports often omit the
    /// empty debit/credit cell entirely in the PDF text stream.
    struct Columns {
        enum Role: Hashable { case debit, credit, amount, balance }
        struct Column { let role: Role; let center: CGFloat }
        let columns: [Column]

        init?(_ line: Line) {
            let key = CardValues.key(line.text)
            guard CardPDF.mentions(key, english: ["date"], other: CardPDF.headingDates),
                  CardPDF.mentions(key, english: ["description", "merchant", "details", "transaction", "particulars"], other: CardPDF.headingNames) else { return nil }
            var found: [Column] = []
            let f = line.fragments
            for (i, fragment) in f.enumerated() {
                let role: Role
                switch CardTable.column(fragment.text) {
                case "withdrawals subtractions", "withdrawals debits", "debits withdrawals", "debit", "debits", "withdrawal", "withdrawals", "charges", "subtractions", "out": role = .debit
                case "deposits additions", "deposits credits", "credits deposits", "credit", "credits", "deposit", "deposits", "additions", "payments", "in": role = .credit
                case "balance": role = .balance
                case "amount":
                    if i > 0, ["debit", "credit", "withdrawal", "deposit"].contains(CardValues.key(f[i-1].text)) { continue }
                    role = .amount
                default: continue
                }
                found.append(Column(role: role, center: fragment.rect.midX))
            }
            // A main amount column alongside debit/credit columns can represent a subtotal or foreign currency amount.
            guard !found.isEmpty, Set(found.map(\.role)).count == found.count,
                  !(found.contains(where: { $0.role == .amount }) && found.contains(where: { $0.role == .credit || $0.role == .debit })) else { return nil }
            self.columns = found
        }

        func role(at x: CGFloat) -> Role? {
            let nearest = columns.sorted { abs($0.center - x) < abs($1.center - x) }
            guard let best = nearest.first else { return nil }
            if nearest.count > 1 {
                let next = nearest[1]
                let gap = abs(best.center - next.center)
                // A word halfway between columns has no reliable sign.
                guard gap > 0, abs(next.center - x) - abs(best.center - x) > gap * 0.06 else { return nil }
            }
            return best.role
        }
    }

    struct ParsedAmount {
        let amount: Decimal
        let runningBalance: Decimal?
        let merchant: String
        let mayInferSign: Bool
    }

    /// “Loyer 1 234,56” can print a thousands group as a separate word. Refuse to guess.
    private static func splitsGroup(_ merchant: String, _ amount: String) -> Bool {
        guard let last = merchant.split(separator: " ").last, (1...3).contains(last.count), last.allSatisfy(\.isASCIIDigit) else { return false }
        let digits = amount.drop { !$0.isASCIIDigit }
        return digits.prefix(while: \.isASCIIDigit).count == 3 && digits.dropFirst(3).first.map { $0 == "," || $0 == "." } == true
    }

    static func amounts(_ fields: [String], line: Line, columns: Columns?, convention: CardAmountConvention, balanceConvention: CardAmountConvention,
                        section: String?, decimal: Character?) -> ParsedAmount? {
        var merchant = fields[3].trimmingCharacters(in: .whitespaces)
        let value = fields[4].trimmingCharacters(in: .whitespaces)
        let needsColumns = columns?.columns.contains(where: { $0.role != .amount }) == true
        if needsColumns, let columns {
            let pieces = financialAmounts.matches(in: line.text, range: NSRange(line.text.startIndex..., in: line.text))
            guard (1...3).contains(pieces.count), let first = pieces.first, let last = pieces.last else { return nil }
            let ns = line.text as NSString
            let prefix = ns.substring(to: first.range.location).trimmingCharacters(in: .whitespaces)
            guard let lead = groups(merchantPrefix, in: prefix) else { return nil }
            merchant = lead[1]
            if decimal == ",", splitsGroup(merchant, ns.substring(with: first.range)) { return nil }
            var previousEnd = first.range.location
            var values: [Columns.Role: (Decimal, String)] = [:]
            for token in pieces {
                let gap = NSRange(location: previousEnd, length: token.range.location - previousEnd)
                guard ns.substring(with: gap).trimmingCharacters(in: .whitespaces).isEmpty,
                      let center = line.center(of: token.range), let role = columns.role(at: center), values[role] == nil else { return nil }
                let raw = ns.substring(with: token.range).trimmingCharacters(in: .whitespaces)
                let sign = role == .balance ? balanceConvention : (role == .amount ? convention : .signedLedger)
                guard let v = CardValues.amount(raw, convention: sign, decimal: decimal) else { return nil }
                if (role == .debit && raw.uppercased().hasSuffix("CR")) || (role == .credit && raw.uppercased().hasSuffix("DR")) { return nil }
                values[role] = (v,raw)
                previousEnd = NSMaxRange(token.range)
            }
            guard NSMaxRange(last.range) == ns.length else { return nil }
            let debit = values[.debit]?.0 ?? 0, credit = values[.credit]?.0 ?? 0
            if let raw = values[.amount] { return ParsedAmount(amount: sectionAmount(raw.0, raw: raw.1, section: section), runningBalance: values[.balance]?.0, merchant: merchant, mayInferSign: section == nil && !explicitSign(raw.1)) }
            guard (values[.credit] != nil || values[.debit] != nil), debit == 0 || credit == 0 else { return nil }
            return ParsedAmount(amount: abs(credit) - abs(debit), runningBalance: values[.balance]?.0, merchant: merchant, mayInferSign: false)
        }
        guard groups(extraAmount, in: merchant) == nil, !(decimal == "," && splitsGroup(merchant, value)),
              let amount = CardValues.amount(value, convention: convention, decimal: decimal) else { return nil }
        return ParsedAmount(amount: sectionAmount(amount, raw: value, section: section), runningBalance: nil, merchant: merchant, mayInferSign: false)
    }

    static func explicitSign(_ raw: String) -> Bool {
        let text = raw.uppercased()
        return text.hasSuffix("CR") || text.hasSuffix("DR") || text.contains(where: { "+-−(".contains($0) })
    }

    static func sectionAmount(_ value: Decimal, raw: String, section: String?) -> Decimal {
        if !explicitSign(raw) {
            if section == "charge" { return -abs(value) }
            if ["credit", "deposit", "payment"].contains(section) { return abs(value) }
        }
        return value
    }
}

extension CardPDF {
    struct RunningBalance {
        let value: Decimal
        let mayInferSign: Bool
    }

    /// Issuers print tables in either chronological order. A consecutive running balance
    /// can disambiguate an unsigned amount, provided the exact printed magnitude agrees.
    static func checkRunningBalances(_ result: inout CardStatementPreview, running: [Int: RunningBalance], opening: Decimal?) {
        let rows = result.rows
        let ascending = zip(rows, rows.dropFirst()).allSatisfy { $0.date <= $1.date }
        let descending = zip(rows, rows.dropFirst()).allSatisfy { $0.date >= $1.date }
        // Some statements sort into transaction-type sections. Their overall balances can
        // still reconcile, but the displayed rows do not describe a consecutive balance path.
        guard ascending || descending else { return }
        func corrections(_ order: [Int]) -> [Int: Decimal]? {
            var current = opening
            var consecutive = opening != nil
            var changes: [Int: Decimal] = [:]
            for i in order {
                let row = rows[i]
                if let observed = running[i] {
                    if let current, observed.value != current + row.amount {
                        let delta = observed.value - current
                        guard consecutive, observed.mayInferSign, abs(delta) == abs(row.amount) else { return nil }
                        changes[i] = delta
                    }
                    current = observed.value
                    consecutive = true
                } else {
                    current = current.map { $0 + row.amount }
                    consecutive = false
                }
            }
            return changes
        }
        var options: [[Int: Decimal]] = []
        if ascending, let changes = corrections(Array(rows.indices)) { options.append(changes) }
        if descending, let changes = corrections(Array(rows.indices.reversed())) { options.append(changes) }
        guard let changes = options.first, options.allSatisfy({ $0 == changes }) else {
            result.issues.append("The transaction amounts or signs disagree with the printed running balances. Check the source or export the transactions as CSV.")
            return
        }
        for (i, amount) in changes {
            let row = rows[i]
            let category = CardValues.category(merchant: row.merchant, type: "", supplied: "", amount: amount,
                                               accountKind: result.detectedAccountKind)
            result.rows[i] = CardStatementRow(id: row.id, date: row.date, merchant: row.merchant, amount: amount,
                evidence: row.evidence, category: category, sourceID: row.sourceID)
        }
    }
}
