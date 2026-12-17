import Foundation

/// A separate, editable import. Never part of a LedgerSnapshot until explicitly resolved.
/// No source file, path, OCR text or parser diagnostics are retained.
public struct StatementDraft: Codable, Sendable, Identifiable, Equatable {
    public struct Entry: Codable, Sendable, Identifiable, Equatable {
        public let id: UUID
        public var date: Date
        public var merchant: String
        public var amount: Decimal
        public var category: String
        public let sourceID: String?

        public init(date: Date, merchant: String, amount: Decimal, category: String, sourceID: String? = nil) {
            id = UUID()
            self.date = date
            self.merchant = merchant
            self.amount = amount
            self.category = category
            self.sourceID = sourceID
        }
    }

    public let id: String
    public let kind: AccountKind?
    public let institution: String?
    public let suffix: String?
    public let currency: String?
    public let start: Date?
    public let end: Date?
    public let opening: Decimal?
    public let closing: Decimal?
    public var rows: [Entry]

    public init(digest: String, kind: AccountKind?, institution: String?, suffix: String?, currency: String?,
                start: Date?, end: Date?, opening: Decimal?, closing: Decimal?, rows: [Entry]) {
        id = digest
        self.kind = kind
        self.institution = institution
        self.suffix = suffix
        self.currency = currency
        self.start = start
        self.end = end
        self.opening = opening
        self.closing = closing
        self.rows = rows
    }

    public var calculated: Decimal? { opening.map { rows.reduce($0) { $0 + $1.amount } } }
    public var difference: Decimal? {
        guard let calculated, let closing else { return nil }
        return closing - calculated
    }
}
