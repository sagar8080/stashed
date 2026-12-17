import Foundation
import FinanceCore

extension CardStatementPreview {
    /// A balance gap or excess precision can be repaired with row edits.
    /// Mixed accounts, unreadable pages and duplicate IDs still need a new reading.
    public var canDraft: Bool {
        !rows.isEmpty && !requiresStatementEnd && !explicitNoActivity &&
            issues.allSatisfy { $0 == Self.balanceIssue || $0 == Self.precisionIssue }
    }

    public func draft(digest: String) -> StatementDraft? {
        guard canDraft else { return nil }
        return StatementDraft(digest: digest, kind: detectedAccountKind, institution: detectedInstitution,
            suffix: detectedAccountSuffix, currency: detectedCurrency, start: detectedStatementStart,
            end: detectedStatementEnd, opening: detectedOpeningBalance, closing: detectedBalance,
            rows: rows.map { .init(date: $0.date, merchant: $0.merchant, amount: $0.amount, category: $0.category,
                                   sourceID: extractionSource == .native ? $0.sourceID : nil) })
    }
}

extension StatementDraft {
    /// Rebuild a normal preview and run the original account and posting checks again.
    public func resolved(account: FinancialAccount, today: Date = .now) throws -> StatementEvidence {
        let calendar = Calendar.current
        let close = calendar.startOfDay(for: account.asOf)
        guard !rows.isEmpty, close <= today,
              end.map({ calendar.isDate($0, inSameDayAs: close) }) ?? true,
              closing.map({ $0 == account.balance }) ?? true,
              opening.map({ CurrencyPrecision.isExact($0, currency: account.currency) }) ?? true,
              CurrencyPrecision.isExact(account.balance, currency: account.currency) else {
            throw ProviderError.invalidStatement("Check the closing date and signed closing balance against the statement.")
        }
        var preview = CardStatementPreview()
        preview.detectedAccountKind = kind
        preview.detectedCurrency = currency
        preview.detectedOpeningBalance = opening
        preview.detectedBalance = account.balance
        preview.detectedStatementEnd = close
        preview.rows = try rows.map { row in
            let name = row.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, row.date.timeIntervalSinceReferenceDate.isFinite,
                  CurrencyPrecision.isExact(row.amount, currency: account.currency),
                  start.map({ calendar.startOfDay(for: row.date) >= calendar.startOfDay(for: $0) }) ?? true else {
                throw ProviderError.invalidStatement("Check the description, date and signed amount of each transaction.")
            }
            return CardStatementRow(id: row.id.uuidString, date: row.date, merchant: name, amount: row.amount,
                                    evidence: "Reviewed transaction", category: row.category, sourceID: row.sourceID)
        }
        preview.checkPrintedBalances()
        var snapshot = try CardStatementImporter.checked(preview).snapshot(account: account, closingBalance: account.balance, balanceDate: close)
        var intervals = [StatementInterval]()
        if let start, let opening, let prior = calendar.date(byAdding: .day, value: -1, to: start) {
            snapshot.balances.append(.init(accountID: account.id, date: prior, amount: opening))
            intervals.append(.init(accountID: account.id, firstDay: start, lastDay: close))
        }
        return StatementEvidence(digest: id, snapshot: snapshot, intervals: intervals, suffixes: suffix.map { [account.id: $0] } ?? [:])
    }
}
