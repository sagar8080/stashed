import SwiftUI
import FinanceCore

private struct MonthlyRequest<Input: Equatable & Sendable>: Equatable, Sendable {
    let revision: UInt64
    let currency: String
    let calendar: Calendar
    let month: Date
    let through: Date
    let input: Input

    func sameLedger(as other: Self) -> Bool {
        (revision, currency, month, through) == (other.revision, other.currency, other.month, other.through) && calendar == other.calendar
    }
}

/// Keep ledger scans out of SwiftUI layout. The cache holds only the most recent
/// result for each report type and is cleared on publication or lock.
struct MonthlyReport<Input: Equatable & Sendable, Report: Sendable, Content: View>: View {
    let state: AppState
    let input: Input
    var currentMonth = false
    /// Keeps the last report up while a change to `input` alone is worked out, so a click doesn’t blank the screen.
    var keepsWhileUpdating = false
    let calculate: @Sendable (LedgerAnalytics, Date, Date, Input) throws -> Report
    @ViewBuilder let content: (Report) -> Content

    private typealias Key = MonthlyRequest<Input>

    @State private var result: (Key, Report)?

    private var key: Key {
        let calendar = Calendar.current
        let date = currentMonth ? state.reference : state.selectionDate
        return Key(revision: state.ledgerRevision, currency: state.currency, calendar: calendar,
                   month: calendar.dateInterval(of: .month, for: date)?.start ?? date,
                   through: currentMonth ? state.throughToday : state.periodEnd, input: input)
    }

    var body: some View {
        let request = key
        Group {
            if let result, result.0 == request || keepsWhileUpdating && result.0.sameLedger(as: request), state.isReady, !state.isLocked {
                content(result.1)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, Space.x3)
            }
        }
        .task(id: request) {
            let snapshot = state.snapshot, placements = state.overlay.categoryGroups, build = calculate
            guard let value = try? await state.screenReport(for: request, build: {
                var analytics = LedgerAnalytics(snapshot: snapshot, currency: request.currency, calendar: request.calendar)
                analytics.placements = placements
                try Task.checkCancellation()
                return try build(analytics, request.month, request.through, request.input)
            }), !Task.isCancelled, request == key, state.isReady, !state.isLocked else { return }
            result = (request, value)
        }
    }
}
