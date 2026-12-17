import FinanceCore
import Foundation

/// What a second, independent reading of the same PDF says about the first.
///
/// The text reader takes the characters stored in the PDF; the table reader looks at the page images. A row both
/// find with the same day and amount is supported twice. Descriptions are compared loosely, because image
/// recognition misreads a letter far more often than either reader misplaces a posting.
public struct StatementAgreement: Sendable, Equatable {
    public struct Posting: Sendable, Equatable {
        public let date: Date
        public let merchant: String
        public let amount: Decimal
    }

    public enum Difference: Sendable, Equatable {
        /// Only the text reader found this posting.
        case onlyText(Posting)
        /// Only the table reader found this posting.
        case onlyTable(Posting)
        /// Both found the posting on this day, with different amounts.
        case amount(text: Posting, table: Decimal)
        /// Both found the posting with this amount, on different days.
        case date(text: Posting, table: Date)
        case openingBalance(text: Decimal, table: Decimal)
        case closingBalance(text: Decimal, table: Decimal)
        case closingDate(text: Date, table: Date)
    }

    /// Postings both readers found with the same day and amount.
    public let matched: Int
    public let differences: [Difference]
    /// Matched postings whose descriptions read differently. These don't count against agreement.
    public let descriptions: [(text: String, table: String)]
    /// Why there is no second reading to compare, such as a page the table reader could not verify.
    public let unavailable: String?
    /// True when both readings printed the same closing balance, so the agreement covers the balance too.
    public let comparedBalance: Bool

    public var agrees: Bool { unavailable == nil && differences.isEmpty }
    /// A day the two readings place differently. Reconciling to the printed balances cannot settle this, so it needs a look.
    public var datesDiffer: Bool {
        differences.contains { if case .date = $0 { true } else if case .closingDate = $0 { true } else { false } }
    }
    public var disagrees: Bool { unavailable == nil && !differences.isEmpty }

    public static func == (a: Self, b: Self) -> Bool {
        a.matched == b.matched && a.differences == b.differences && a.unavailable == b.unavailable &&
        a.comparedBalance == b.comparedBalance && a.descriptions.map(\.text) == b.descriptions.map(\.text) &&
        a.descriptions.map(\.table) == b.descriptions.map(\.table)
    }

    public static func unavailable(_ reason: String) -> Self {
        Self(matched: 0, differences: [], descriptions: [], unavailable: reason, comparedBalance: false)
    }

    public static func compare(text: CardStatementPreview, table: CardStatementPreview) -> Self {
        guard table.issues.isEmpty, !table.requiresStatementEnd else {
            return .unavailable("The table reader could not read every row of this PDF.")
        }
        struct Key: Hashable { let day: String; let amount: Decimal }
        func key(_ row: CardStatementRow) -> Key { Key(day: ImportValue.dayString(row.date), amount: row.amount) }
        func posting(_ row: CardStatementRow) -> Posting { Posting(date: row.date, merchant: row.merchant, amount: row.amount) }

        var waiting: [Key: [CardStatementRow]] = [:]
        for row in table.rows { waiting[key(row), default: []].append(row) }
        var matched = 0, descriptions: [(text: String, table: String)] = []
        var leftText: [CardStatementRow] = []
        for row in text.rows {
            guard var candidates = waiting[key(row)], !candidates.isEmpty else { leftText.append(row); continue }
            let index = candidates.firstIndex { sameName($0.merchant, row.merchant) } ?? 0
            let other = candidates.remove(at: index)
            waiting[key(row)] = candidates
            matched += 1
            if !sameName(other.merchant, row.merchant) { descriptions.append((row.merchant, other.merchant)) }
        }
        // Table rows in their printed order, so the review lists them as the statement does.
        var leftTable = table.rows.filter { row in
            guard var candidates = waiting[key(row)], !candidates.isEmpty else { return false }
            candidates.removeFirst()
            waiting[key(row)] = candidates
            return true
        }

        var differences: [Difference] = []
        for row in leftText {
            let day = ImportValue.dayString(row.date)
            if let index = leftTable.firstIndex(where: { ImportValue.dayString($0.date) == day && sameName($0.merchant, row.merchant) }) {
                differences.append(.amount(text: posting(row), table: leftTable.remove(at: index).amount))
            } else if let index = leftTable.firstIndex(where: { $0.amount == row.amount && sameName($0.merchant, row.merchant) }) {
                differences.append(.date(text: posting(row), table: leftTable.remove(at: index).date))
            } else {
                differences.append(.onlyText(posting(row)))
            }
        }
        differences += leftTable.map { .onlyTable(posting($0)) }

        if let a = text.detectedOpeningBalance, let b = table.detectedOpeningBalance, a != b {
            differences.append(.openingBalance(text: a, table: b))
        }
        var comparedBalance = false
        if let a = text.detectedBalance, let b = table.detectedBalance {
            if a == b { comparedBalance = true } else { differences.append(.closingBalance(text: a, table: b)) }
        }
        if let a = text.detectedStatementEnd, let b = table.detectedStatementEnd, ImportValue.dayString(a) != ImportValue.dayString(b) {
            differences.append(.closingDate(text: a, table: b))
        }
        return Self(matched: matched, differences: differences, descriptions: descriptions, unavailable: nil,
                    comparedBalance: comparedBalance)
    }

    /// Letters and digits only, so spacing and punctuation that image recognition drops don't count.
    private static func sameName(_ a: String, _ b: String) -> Bool {
        func fold(_ text: String) -> String { String(CardValues.fold(text).lowercased().filter { $0.isLetter || $0.isNumber }) }
        let x = fold(a), y = fold(b)
        return x == y || (!x.isEmpty && !y.isEmpty && (x.contains(y) || y.contains(x)))
    }
}

extension CardStatementImporter {
    /// Reads a PDF with the text reader, then checks a usable result against the table reader's view of the page images.
    /// The second reading never changes the rows: it only reports where the two disagree.
    public static func previewCheckedTwice(data: Data, filename: String, convention: CardAmountConvention = .signedLedger,
                                           statementEnd: Date? = nil, accountKind: AccountKind? = nil) async throws -> CardStatementPreview {
        var first = try await preview(data: data, filename: filename, convention: convention,
                                      statementEnd: statementEnd, accountKind: accountKind)
        guard (filename as NSString).pathExtension.lowercased() == "pdf", first.canImport, !first.rows.isEmpty else { return first }
        do {
            let second = try await previewWithDocumentRecognition(data: data, convention: convention,
                statementEnd: statementEnd ?? first.detectedStatementEnd, accountKind: accountKind, corroborated: false)
            first.secondReading = .compare(text: first, table: second)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            first.secondReading = .unavailable((error as? LocalizedError)?.errorDescription ?? "The table reader could not read this PDF.")
        }
        return first
    }
}
