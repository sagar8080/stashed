import Foundation
import FinanceCore
import CryptoKit

extension CardStatementPreview {
    mutating func readIdentity(_ raw: String) {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = CardValues.key(line)
        if let suffix = CardPDF.Format.accountSuffix(line) {
            if let previous = detectedAccountSuffix, previous != suffix { issues.append("Multiple account suffixes.") }
            detectedAccountSuffix = suffix
        }
        if let kind = CardPDF.Format.accountKind(words) {
            if let previous = detectedAccountKind, previous != kind { issues.append("Multiple account types.") }
            detectedAccountKind = kind
        }
        if words.hasPrefix("currency "), let code = words.split(separator: " ").last, code.count == 3 {
            if let previous = detectedCurrency, previous != code.uppercased() { issues.append("Multiple currencies.") }
            detectedCurrency = code.uppercased()
        }
        let label = line.range(of: #"(?i)^(institution|bank name|issuer)\s*:?\s+"#, options: .regularExpression)
        let heading = line.range(of: #"(?i)^[\p{L} &.'-]{2,60} (bank|credit union|cooperative|bancorp)$"#, options: .regularExpression)
        guard label != nil || heading != nil else { return }
        let name = label.map { String(line[$0.upperBound...]) } ?? line
        guard !name.isEmpty, name.count <= 80 else { return }
        if let previous = detectedInstitution, CardValues.key(previous) != CardValues.key(name) {
            issues.append("Multiple institutions.")
        }
        detectedInstitution = name
    }
}

public enum AutomaticStatement {
    public enum Issue: String, Error, Sendable {
        case identity = "Account details are incomplete or ambiguous."
        case verification = "Dates, signs or balances need verification."
        case conflict = "The statement conflicts with existing records."
        case unreadable = "A readable supported statement is needed."
    }

    public static func identity(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public enum Intake: Sendable {
        case verified(StatementEvidence)
        case review(StatementDraft, Issue)
    }

    public static func read(data: Data, filename: String, today: Date = Date()) async throws -> StatementEvidence {
        switch try await intake(data: data, filename: filename, today: today) {
        case .verified(let document): return document
        case .review(_, let issue): throw issue
        }
    }

    public static func intake(data: Data, filename: String, today: Date = Date()) async throws -> Intake {
        try Task.checkCancellation()
        let digest = identity(of: data)
        let type = (filename as NSString).pathExtension.lowercased()
        let calendar = Calendar.current
        if type == "ofx" || type == "qfx" {
            let bank = try OFXImportProvider(data: data, elementLimit: StatementLimits.xmlElements, forReview: true)
            let accounts = bank.snapshot.accounts
            guard Set(accounts.map(\.id)).count == accounts.count,
                  accounts.allSatisfy({ calendar.startOfDay(for: $0.asOf) <= today && $0.institution != "Statement import" }) else {
                throw Issue.identity
            }
            guard !accounts.isEmpty, accounts.allSatisfy({ CurrencyPrecision.isValid($0.currency) }) else { throw Issue.identity }
            let closes = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, calendar.startOfDay(for: $0.asOf)) })
            guard Set(bank.snapshot.transactions.map(TransactionKey.init)).count == bank.snapshot.transactions.count,
                  bank.snapshot.transactions.allSatisfy({ row in
                      guard let close = closes[row.accountID] else { return false }
                      return calendar.startOfDay(for: row.date) <= close
                  }) else { throw Issue.verification }
            var suffixes = [String: String]()
            for account in accounts {
                let digits = account.name.suffix(4)
                if digits.count == 4 && digits.allSatisfy(\.isNumber) { suffixes[account.id] = String(digits) }
            }
            let currencies = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.currency) })
            guard accounts.allSatisfy({ CurrencyPrecision.isExact($0.balance, currency: $0.currency) }) else {
                throw Issue.verification
            }
            if !bank.snapshot.transactions.allSatisfy({ CurrencyPrecision.isExact($0.amount, currency: currencies[$0.accountID] ?? "") }) {
                // A draft edits one account at a time. Never accept just the
                // readable part of a multi-account document.
                guard accounts.count == 1, let account = accounts.first else { throw Issue.verification }
                let draft = StatementDraft(digest: digest, kind: account.kind, institution: account.institution,
                    suffix: suffixes[account.id], currency: account.currency, start: bank.intervals.first?.firstDay,
                    end: account.asOf, opening: nil, closing: account.balance, rows: bank.snapshot.transactions.map {
                        .init(date: $0.date, merchant: $0.merchant, amount: $0.amount, category: $0.category, sourceID: $0.id)
                    })
                return .review(draft, .verification)
            }
            return .verified(StatementEvidence(digest: digest, snapshot: bank.snapshot, intervals: bank.intervals, suffixes: suffixes))
        }
        guard ["pdf", "csv", "xlsx"].contains(type) else { throw Issue.unreadable }
        var preview = try await CardStatementImporter.previewCheckedTwice(data: data, filename: filename)
        let useTables = type == "pdf" && !preview.canImport && !preview.usedOCR && preview.detectedBalance == nil
        if useTables {
            try Task.checkCancellation()
            preview = try await CardStatementImporter.previewWithDocumentRecognition(data: data, convention: .signedLedger,
                                                                                     statementEnd: nil, accountKind: nil)
        }
        if let sign = preview.verifiedAlternative {
            try Task.checkCancellation()
            let original = preview
            // Require the same corroboration as the original reader before accepting a correction.
            if useTables {
                preview = try await CardStatementImporter.previewWithDocumentRecognition(data: data, convention: sign,
                                                                                         statementEnd: nil, accountKind: nil)
            } else {
                preview = try await CardStatementImporter.previewCheckedTwice(data: data, filename: filename, convention: sign)
            }
            guard original.hasSameSignEvidence(as: preview) else { throw Issue.verification }
        }
        do {
            return .verified(try verified(preview, digest: digest, today: today, calendar: calendar))
        } catch let issue as Issue {
            guard let draft = preview.draft(digest: digest) else { throw issue }
            return .review(draft, issue)
        }
    }

    private static func verified(_ preview: CardStatementPreview, digest: String, today: Date,
                                 calendar: Calendar) throws -> StatementEvidence {
        guard let bank = preview.detectedInstitution, let suffix = preview.detectedAccountSuffix,
              let kind = preview.detectedAccountKind, let currency = preview.detectedCurrency,
              CurrencyPrecision.isValid(currency) else { throw Issue.identity }
        guard preview.canImport, preview.reconcilesPrintedBalances, preview.notices.isEmpty, preview.hasExactAmounts(in: currency),
              preview.secondReading?.disagrees != true, let end = preview.detectedStatementEnd,
              calendar.startOfDay(for: end) <= today, let closing = preview.detectedBalance else { throw Issue.verification }
        let account = CardStatementImporter.account(name: "\(kind.rawValue.capitalized) • \(suffix)", institution: bank,
            kind: kind, currency: currency, closingBalance: closing, asOf: end)
        var snapshot = try preview.snapshot(account: account, closingBalance: closing, balanceDate: end)
        var intervals = [StatementInterval]()
        if let first = preview.detectedStatementStart, let opening = preview.detectedOpeningBalance,
           let prior = calendar.date(byAdding: .day, value: -1, to: first) {
            guard first <= end, snapshot.transactions.allSatisfy({ $0.date >= calendar.startOfDay(for: first) }) else {
                throw Issue.verification
            }
            snapshot.balances.append(.init(accountID: account.id, date: prior, amount: opening))
            intervals.append(.init(accountID: account.id, firstDay: first, lastDay: end))
        }
        return StatementEvidence(digest: digest, snapshot: snapshot, intervals: intervals, suffixes: [account.id: suffix])
    }
}
