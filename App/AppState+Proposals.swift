import Foundation
import FoundationModels
import FinanceCore
import FinanceIntelligence

/// Changes asked for in Ask Stashed, by the workbook answer each one belongs to. The card on the page
/// reads its state from here, so an approved or declined change stays that way after a lock.
struct SavedProposals: WorkspaceFeature {
    static let key = "proposals.v1"

    enum Status: String, Codable, Sendable { case open, approved, undone, declined }

    /// What the card says would change. Every figure comes from the ledger, not from a model.
    enum Effect: Codable, Equatable, Sendable {
        /// `adds` is true when a rule would be saved as well.
        case category(from: [CategoryPlan.Part], byHand: Int, adds: Bool, canLast: Bool)
        case budget(old: Decimal?, spent: Decimal)
        case goal(saved: Decimal, monthly: Decimal, oldTarget: Decimal?, oldMonthly: Decimal?)

        /// Spending moves on while a card waits. Only what Approve would write has to match.
        func matches(_ other: Effect) -> Bool {
            if case .budget(let old, _) = self, case .budget(let new, _) = other { return old == new }
            return self == other
        }

        var changesNothing: Bool {
            if case .category(let from, _, let adds, _) = self { return from.isEmpty && !adds }
            return false
        }
    }

    struct Edit: Codable, Equatable, Sendable {
        let key: TransactionKey
        let old: TransactionEdit
        let new: TransactionEdit
    }

    enum Undo: Codable, Equatable, Sendable {
        case category(rule: CategoryRule?, edits: [Edit])
        case budget(old: BudgetLimit?, new: BudgetLimit)
        case goal(old: SavingsPlan?, new: SavingsPlan)
    }

    struct Record: Codable, Equatable, Sendable {
        var currency: String
        /// The one thing to settle first, with ways to settle it.
        var question: String?
        var choices: [ProposalChoice] = []
        var change: ProposalChange?
        var effect: Effect?
        var status = Status.open
        var decided: Date?
        var undo: Undo?
    }

    var records: [String: Record] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        records = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([String: Record].self, forKey: .records) ?? [:]
    }
}

extension ProposalChange {
    /// One plain line, kept as the answer's text for copying.
    func sentence(_ currency: String) -> String {
        switch self {
        case .category(_, let merchant, let category, let always): (always ? "Always file " : "Move ") + merchant + (always ? " under " : " to ") + category + "."
        case .budget(let category, let limit): "Limit \(category) to \(money(limit, currency)) a month."
        case .goal(let name, let target, let month): "Save \(money(target, currency)) for \(name) by \(Self.title(month))."
        }
    }

    /// "June 2027" for 2027-06.
    static func title(_ month: String) -> String {
        guard let year = Int(month.prefix(4)), let number = Int(month.suffix(2)),
              let date = Calendar.current.date(from: DateComponents(year: year, month: number, day: 1)) else { return month }
        return date.formatted(.dateTime.month(.wide).year())
    }
}

extension AppState {
    func proposal(_ entry: UUID) -> SavedProposals.Record? { feature(SavedProposals.self).records[entry.uuidString] }

    // MARK: Reading a line

    /// Apple's on-device model, for wording the grammar can't place. It's given the line and the category names.
    private var proposalReader: (any ProposalWordingReader)? {
        #if DEBUG
        if let testProposalReader { return testProposalReader }
        #endif
        guard !intelligence.privacySettingsUnavailable, intelligence.useOnDeviceModel, SystemLanguageModel.default.isAvailable else { return nil }
        return FoundationModelsProposalReader(model: SystemLanguageModel.default)
    }

    /// The change a line asks for, read on this Mac. `isCertain` is false when only the model could
    /// read it and something is still missing, so a cloud assistant may do better.
    func readProposal(_ line: String) async -> (reading: ProposalReading, isCertain: Bool) {
        guard isReady, !isLocked, ProposalReader.mayAskForChange(line), let book = try? await proposalBook() else { return (.none, true) }
        let reader = ProposalReader(book), plain = reader.read(line)
        if plain != .none { return (plain, true) }
        let reading = (try? await reader.read(line, with: proposalReader)) ?? .none
        if case .ask(_, let choices) = reading { return (reading, !choices.isEmpty) }
        return (reading, true)
    }

    private func proposalBook() async throws -> ProposalBook {
        let shown = snapshot, raw = rawSnapshot, edits = overlay, plans = preferences, unit = currency, today = throughToday
        return try await Self.background {
            ProposalBook(presented: shown, raw: raw, overlay: edits, budgets: plans.budgets, goals: plans.goals, currency: unit, today: today)
        }
    }

    // MARK: Keeping

    /// Puts a change, or the question that settles it, on a page. The card works out its figures when it shows.
    @discardableResult
    func addProposal(_ reading: ProposalReading, question: String, to page: UUID, entry id: UUID = UUID(), asked: Date = .now, engine: Engine = .local(name: "Stashed"),
                     steps: [AssistantStep] = [], replacing old: UUID? = nil) -> Bool {
        var record = SavedProposals.Record(currency: currency), text = ""
        switch reading {
        case .none: return false
        case .ask(let question, let choices): (record.question, record.choices, text) = (question, choices, question)
        case .change(let change): (record.change, text) = (change, change.sentence(currency))
        }
        // The record goes first: a card without one would read as an ordinary answer.
        guard saveProposal(record, for: id, adding: id) else { return false }
        let answer = Workbook.ClaudeAnswer(text: text, tables: [], steps: steps, removedFigure: false, currency: currency, engine: engine, snapshot: answerSnapshot)
        addWorkbookEntry(.init(id: id, question: question, asked: asked, answer: .claude(answer)), to: page, replacing: old)
        return true
    }

    /// Records whose answer has left the workbook go with it.
    @discardableResult
    func saveProposal(_ record: SavedProposals.Record?, for entry: UUID, adding: UUID? = nil) -> Bool {
        let kept = Set(workbook.pages.flatMap(\.entries).map(\.id.uuidString) + [adding?.uuidString].compactMap { $0 })
        return updateFeature(SavedProposals.self) { saved in
            saved.records[entry.uuidString] = record
            saved.records = saved.records.filter { kept.contains($0.key) }
        }
    }

    // MARK: Working out

    private struct WorkedOut: Sendable {
        let change: ProposalChange
        let effect: SavedProposals.Effect
        var plan: CategoryPlan?
    }

    /// What a change would do to the ledger as it is now. Nil when it no longer fits.
    private func workOut(_ change: ProposalChange) async throws -> WorkedOut? {
        let shown = snapshot, raw = rawSnapshot, edits = overlay, plans = preferences, unit = currency, today = throughToday, analytics = analytics
        return try await Self.background {
            let book = ProposalBook(presented: shown, raw: raw, overlay: edits, budgets: plans.budgets, goals: plans.goals, currency: unit, today: today)
            guard case .change(let change) = ProposalReader(book).check(change) else { return nil }
            switch change {
            case .category(let key, _, let category, let always):
                guard let plan = CategoryPlan.make(merchantKey: key, category: category, always: always, presented: shown, raw: raw, overlay: edits) else { return nil }
                return WorkedOut(change: change, effect: .category(from: plan.from, byHand: plan.byHand, adds: plan.rule != nil, canLast: plan.canLast), plan: plan)
            case .budget(let category, _):
                let old = plans.budgets.first { $0.isInCurrency(unit) && SpendingCategory.key($0.category) == SpendingCategory.key(category) }?.limit
                return WorkedOut(change: change, effect: .budget(old: old, spent: analytics.budgetActivity(category: category, month: today, through: today).spent))
            case .goal(let name, let target, let month):
                let old = plans.goals.first { $0.currency.caseInsensitiveCompare(unit) == .orderedSame && ProposalReader.isSameName($0.name, name) }
                guard let count = ProposalReader.contributions(until: month, today: today, calendar: .current),
                      let monthly = SavingsGoal(name: name, target: target, saved: old?.saved ?? 0, monthlyContribution: 0)
                        .contribution(finishingIn: count, digits: CurrencyPrecision.digits(unit)) else { return nil }
                return WorkedOut(change: change, effect: .goal(saved: old?.saved ?? 0, monthly: monthly, oldTarget: old?.target, oldMonthly: old?.monthly))
            }
        }
    }

    /// Brings an open card up to date with the ledger. False when the change no longer fits.
    @discardableResult
    func refreshProposal(_ entry: UUID) async -> Bool {
        guard var record = proposal(entry), record.status == .open, let change = record.change, record.currency == currency else { return true }
        let opened = session, revision = ledgerRevision
        let result = try? await workOut(change)
        guard session == opened, ledgerRevision == revision, !Task.isCancelled, proposal(entry) == record else { return true }
        guard let result else { return false }
        (record.change, record.effect) = (result.change, result.effect)
        return record == proposal(entry) || saveProposal(record, for: entry)
    }

    /// Settles a question with one of its choices.
    func chooseProposal(_ choice: ProposalChoice, for entry: UUID) async {
        guard var record = proposal(entry), record.status == .open, record.choices.contains(choice) else { return }
        (record.question, record.choices, record.change, record.effect) = (nil, [], choice.change, nil)
        if saveProposal(record, for: entry) { await refreshProposal(entry) }
    }

    func setProposalLasting(_ always: Bool, for entry: UUID) async {
        guard var record = proposal(entry), record.status == .open, case .category(let key, let merchant, let category, _)? = record.change else { return }
        record.change = .category(merchantKey: key, merchant: merchant, category: category, always: always)
        if saveProposal(record, for: entry) { await refreshProposal(entry) }
    }

    // MARK: Deciding

    /// Makes the change exactly as the card shows it. The change is worked out again first, and if the
    /// ledger has moved on the card is updated and nothing else happens. Returns what went wrong, if anything did.
    func approveProposal(_ entry: UUID) async -> String? {
        guard isReady, !isLocked, let record = proposal(entry), record.status == .open, let change = record.change, let effect = record.effect else { return nil }
        guard record.currency == currency else { return "Switch to \(record.currency) to approve this." }
        guard !isBusy else { return "Stashed is updating your records. Try again in a moment." }
        let opened = session, revision = ledgerRevision, plans = preferences
        let result = try? await workOut(change)
        guard session == opened, !isLocked, proposal(entry) == record else { return nil }
        guard let result, ledgerRevision == revision, preferences == plans else { return "Your records changed. Check this again." }
        guard result.effect.matches(effect), result.change == change else {
            var next = record
            (next.change, next.effect) = (result.change, result.effect)
            saveProposal(next, for: entry)
            return "Your records changed. Check the new figures."
        }
        guard !result.effect.changesNothing else { return nil }
        guard let undo = apply(result) else { return errorMessage == nil ? "This couldn’t be saved. Try again." : nil }
        var next = record
        (next.effect, next.status, next.decided, next.undo) = (result.effect, .approved, .now, undo)
        guard saveProposal(next, for: entry) else {
            // Without its record the change couldn't be undone from the page, so take it back now.
            _ = revert(undo)
            return "This couldn’t be saved, so nothing changed."
        }
        return nil
    }

    private func apply(_ result: WorkedOut) -> SavedProposals.Undo? {
        switch result.change {
        case .category:
            guard let plan = result.plan else { return nil }
            let before = overlay
            if let rules = plan.rules, !saveRules(rules) { return nil }
            if !plan.edits.isEmpty, !setEdits(plan.edits) {
                if plan.rules != nil { saveRules(before.rules) }
                return nil
            }
            let rule = plan.rule.flatMap { added in overlay.rules.first { $0.id == added.id } }
            return .category(rule: rule, edits: plan.edits.keys.sorted { $0.rowKey < $1.rowKey }.map {
                .init(key: $0, old: before.edits[$0] ?? TransactionEdit(), new: overlay.edits[$0] ?? TransactionEdit())
            })
        case .budget(let category, let limit):
            let unit = currency
            let old = preferences.budgets.first { $0.isInCurrency(unit) && SpendingCategory.key($0.category) == SpendingCategory.key(category) }
            var new = old ?? BudgetLimit(category: category, limit: limit, currency: unit)
            new.limit = limit
            return save(new) ? .budget(old: old, new: new) : nil
        case .goal(let name, let target, _):
            guard case .goal(let saved, let monthly, _, _) = result.effect else { return nil }
            let unit = currency
            let old = preferences.goals.first { $0.currency.caseInsensitiveCompare(unit) == .orderedSame && ProposalReader.isSameName($0.name, name) }
            var new = old ?? SavingsPlan(name: name, target: target, saved: saved, monthly: monthly, currency: unit)
            (new.target, new.monthly) = (target, monthly)
            return save(new) ? .goal(old: old, new: new) : nil
        }
    }

    private func save(_ item: BudgetLimit) -> Bool {
        updatePreferences { plans in
            if let index = plans.budgets.firstIndex(where: { $0.id == item.id }) { plans.budgets[index] = item } else { plans.budgets.append(item) }
        }
    }

    private func save(_ item: SavingsPlan) -> Bool {
        updatePreferences { plans in
            if let index = plans.goals.firstIndex(where: { $0.id == item.id }) { plans.goals[index] = item } else { plans.goals.append(item) }
        }
    }

    /// Takes an approved change back. Anything the person changed since is left alone, and said.
    func undoProposal(_ entry: UUID) -> String? {
        guard isReady, !isLocked, var record = proposal(entry), record.status == .approved, let undo = record.undo else { return nil }
        guard !isBusy else { return "Stashed is updating your records. Try again in a moment." }
        let (done, note) = revert(undo)
        guard done else { return note ?? "This couldn’t be undone. Try again." }
        (record.status, record.decided, record.undo) = (.undone, .now, nil)
        return saveProposal(record, for: entry) ? note : "The change was undone, but this page couldn’t be saved."
    }

    private func revert(_ undo: SavedProposals.Undo) -> (done: Bool, note: String?) {
        switch undo {
        case .category(let rule, let edits):
            let same = edits.filter { (overlay.edits[$0.key] ?? TransactionEdit()) == $0.new }
            let ruleStays = rule.map { added in overlay.rules.contains { $0.id == added.id && $0 != added } } ?? false
            if let rule, overlay.rules.contains(rule), !saveRules(overlay.rules.filter { $0 != rule }) { return (false, nil) }
            if !same.isEmpty, !setEdits(Dictionary(same.map { ($0.key, $0.old) }, uniquingKeysWith: { first, _ in first })) { return (false, nil) }
            let kept = edits.count - same.count
            return (true, ruleStays ? "You edited the rule since, so it stays." : kept == 0 ? nil : "\(Self.count(kept, "transaction")) you changed since stayed as they are.")
        case .budget(let old, let new):
            guard preferences.budgets.contains(new) else { return (false, "This limit changed since. Edit it in Plan.") }
            return (updatePreferences { plans in
                guard let index = plans.budgets.firstIndex(of: new) else { return }
                if let old { plans.budgets[index] = old } else { plans.budgets.remove(at: index) }
            }, nil)
        case .goal(let old, let new):
            guard preferences.goals.contains(new) else { return (false, "This goal changed since. Edit it in Plan.") }
            return (updatePreferences { plans in
                guard let index = plans.goals.firstIndex(of: new) else { return }
                if let old { plans.goals[index] = old } else { plans.goals.remove(at: index) }
            }, nil)
        }
    }

    func declineProposal(_ entry: UUID) {
        guard var record = proposal(entry), record.status == .open else { return }
        (record.status, record.decided) = (.declined, .now)
        saveProposal(record, for: entry)
    }

    /// Opens a declined or undone change again, worked out from the ledger as it is now.
    func reopenProposal(_ entry: UUID) async {
        guard var record = proposal(entry), record.status == .declined || record.status == .undone else { return }
        (record.status, record.decided, record.undo) = (.open, nil, nil)
        if saveProposal(record, for: entry) { await refreshProposal(entry) }
    }
}
