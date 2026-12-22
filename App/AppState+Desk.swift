import Foundation
import FinanceCore
import FinanceIntelligence
import WidgetKit

/// Whether the desktop widget may show figures while the workspace is unlocked. Off until the person chooses it.
struct DeskSettings: WorkspaceFeature {
    static let key = "widget.v1"
    var isOn = false

    init() {}
    init(from decoder: any Decoder) throws {
        isOn = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Bool.self, forKey: .isOn) ?? false
    }
}

extension AppState {
    /// False for a build without the shared folder, such as one signed on a developer's Mac.
    var deskAvailable: Bool { desk.folder != nil }

    func setDesk(_ shown: Bool) {
        guard personalReady, deskAvailable, updateFeature(DeskSettings.self, { $0.isOn = shown }) else { return }
        if shown { scheduleDesk() } else { clearDesk() }
    }

    /// Puts the figures out shortly after anything they depend on settles, and renews them while the workspace stays open.
    func scheduleDesk() {
        deskTask?.cancel()
        deskTask = nil
        guard deskAvailable, personalReady, store != nil, !workspaceHidden, feature(DeskSettings.self).isOn else { return }
        deskTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            while !Task.isCancelled {
                await self?.publishDesk()
                try? await Task.sleep(for: .seconds(DeskShelf.lifetime * 2 / 3))
            }
        }
    }

    func publishDesk() async {
        guard personalReady, !workspaceHidden, feature(DeskSettings.self).isOn else { return }
        let generation = session, revision = ledgerRevision, code = currency, today = Calendar.current.startOfDay(for: throughToday)
        let context = ForecastContext(analytics: analytics, bills: activeBills, through: throughToday, records: records)
        let goals = preferences.goals, bills = recurring(asOf: throughToday)
        let safe = try? await Self.background { context.safeToSpend(goals: goals) }
        guard let safe, !Task.isCancelled, generation == session, revision == ledgerRevision, personalReady, !workspaceHidden, currency == code,
              feature(DeskSettings.self).isOn else { return }
        let first = safe.first
        let figures = DeskFigures(
            safe: first?.available, isEstimate: first?.estimatedFrom != nil,
            account: safe.count > 1 ? snapshot.accounts.first { $0.id == first?.accountID }?.name : nil,
            from: today, until: first?.until ?? Calendar.current.date(byAdding: .day, value: 30, to: today) ?? today, currency: code,
            bills: bills.sorted { ($0.nextDate, $0.id) < ($1.nextDate, $1.id) }.prefix(3).map { .init(name: $0.merchantName, amount: $0.amount, date: $0.nextDate) },
            expires: Date.now.addingTimeInterval(DeskShelf.lifetime))
        guard (try? desk.write(figures)) != nil else { clearDesk(); return }
        WidgetCenter.shared.reloadTimelines(ofKind: DeskShelf.widget)
    }

    /// Takes the figures away and has the widget redraw without them.
    func clearDesk() {
        deskTask?.cancel()
        deskTask = nil
        guard deskAvailable else { return }
        if desk.remove() { WidgetCenter.shared.reloadTimelines(ofKind: DeskShelf.widget) }
    }
}
