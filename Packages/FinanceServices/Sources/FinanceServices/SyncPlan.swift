import Foundation

/// The date ranges one SimpleFIN sync requests.
///
/// SimpleFIN returns about 90 days per request, so a long absence is backfilled oldest first,
/// a few windows per sync. Each sync starts a few days before the last one ended, so postings
/// that settled late are picked up.
public struct SyncPlan: Equatable, Sendable {
    public static let window: TimeInterval = 89 * 86400
    public static let overlap: TimeInterval = 5 * 86400
    /// The most requests one sync makes, to stay within the provider's daily quota.
    public static let requestLimit = 2

    /// Consecutive ranges, oldest first. There is always at least one.
    public let ranges: [DateInterval]
    public let now: Date

    public init(lastSync: Date?, now: Date) {
        var from = lastSync.map { min($0, now).addingTimeInterval(-Self.overlap) } ?? now.addingTimeInterval(-Self.window)
        var ranges: [DateInterval] = []
        repeat {
            let through = min(now, from.addingTimeInterval(Self.window))
            ranges.append(DateInterval(start: from, end: through))
            from = through
        } while from < now && ranges.count < Self.requestLimit
        self.ranges = ranges
        self.now = now
    }

    /// Whether the ranges reach `now`. When they don't, the next sync continues the backfill.
    public var isComplete: Bool { ranges.last?.end == now }
}
