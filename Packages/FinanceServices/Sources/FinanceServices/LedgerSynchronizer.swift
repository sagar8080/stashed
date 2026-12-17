import Foundation
import FinanceCore
import FinanceStorage

public actor LedgerSynchronizer {
    private var isSyncing = false

    public init() {}

    /// The explicit gate also covers suspension while a provider is fetching its snapshot.
    public func sync(provider: any FinancialDataProvider, store: LedgerStore, from: Date, to: Date,
                     source: ImportSource = ImportSource(.sync, label: "Bank sync")) async throws -> LedgerSnapshot {
        guard !isSyncing else { throw SynchronizationError.inProgress }
        guard from <= to else { throw SynchronizationError.invalidDates }
        isSyncing = true
        defer { isSyncing = false }
        let snapshot = try await provider.fetchSnapshot(from: from, to: to)
        try Task.checkCancellation()
        // A statement may already have brought some of these rows into the same account under its own description.
        try store.merge(Self.withoutStatementRepeats(snapshot, stored: try store.snapshot()), source: source)
        return try store.snapshot()
    }
}

extension LedgerSynchronizer {
    /// What a provider reported, without the rows a statement already put in the same account under its own description.
    /// Rows the ledger holds from an earlier sync pass through untouched, so they still update and never claim a statement row.
    static func withoutStatementRepeats(_ incoming: LedgerSnapshot, stored: LedgerSnapshot) -> LedgerSnapshot {
        let statements = stored.transactions.filter { $0.id.hasPrefix("csv-tx:") }
        guard !statements.isEmpty else { return incoming }
        let held = Set(stored.transactions.map(TransactionKey.init))
        var unseen = incoming
        unseen.transactions.removeAll { held.contains(TransactionKey($0)) }
        let repeats = Set(unseen.removingRepeats(of: LedgerSnapshot(transactions: statements)).overlap.repeats.map { TransactionKey($0.incoming) })
        var result = incoming
        result.transactions.removeAll { repeats.contains(TransactionKey($0)) }
        return result
    }
}

public enum SynchronizationError: LocalizedError {
    case inProgress
    case invalidDates

    public var errorDescription: String? {
        switch self {
        case .inProgress: "A sync is already running."
        case .invalidDates: "The start date must come before the end date."
        }
    }
}
