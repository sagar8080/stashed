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
        try store.merge(snapshot, source: source)
        return try store.snapshot()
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
