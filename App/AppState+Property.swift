import FinanceCore
import FinanceStorage
import Foundation

/// What kind of thing each property is, and the loan against it. Its values are ordinary account balances.
struct PropertyBook: WorkspaceFeature {
    static let key = "accounts.property"

    enum Kind: String, CaseIterable, Identifiable {
        case home = "Home", car = "Car", other = "Something else"
        var id: Self { self }
        var symbol: String {
            switch self {
            case .home: "house"
            case .car: "car"
            case .other: "shippingbox"
            }
        }
        /// How far one press moves a value.
        var step: Decimal {
            switch self {
            case .home: 5000
            case .car: 500
            case .other: 50
            }
        }
    }

    struct Item: Codable, Equatable, Sendable {
        var name = ""
        /// The account that holds the loan, typed in by hand or already in the ledger.
        var loan: String?
        var kind: Kind { Kind(rawValue: name) ?? .other }

        private enum CodingKeys: String, CodingKey { case name = "kind", loan }
        init(_ kind: Kind, loan: String? = nil) { name = kind.rawValue; self.loan = loan }
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
            loan = try values.decodeIfPresent(String.self, forKey: .loan)
        }
    }

    /// By account.
    var items: [String: Item] = [:]

    init() {}

    init(from decoder: any Decoder) throws {
        items = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([String: Item].self, forKey: .items) ?? [:]
    }
}

/// What it was worth and what was owed on one day. A nil debt means no loan is being entered.
struct PropertyValue: Sendable {
    let worth: Decimal
    let owed: Decimal?
    let date: Date
}

extension AppState {
    /// Adds a property, and its loan when what is owed is typed in. Net worth counts both from the first value's day.
    func addProperty(_ kind: PropertyBook.Kind, name: String, loan: String?, values: [PropertyValue]) async -> Bool {
        let calendar = Calendar.current, id = UUID().uuidString
        let values = values.sorted { $0.date < $1.date }
        guard let first = values.first, let last = values.last, let before = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: first.date)) else { return false }
        func account(_ prefix: String, _ name: String, _ kind: AccountKind, _ amount: (PropertyValue) -> Decimal?) -> (FinancialAccount, [AccountBalance])? {
            guard let now = amount(last) else { return nil }
            let account = FinancialAccount(id: prefix + id, name: name, institution: "Property", kind: kind, currency: currency.uppercased(), balance: now,
                                           asOf: calendar.startOfDay(for: last.date))
            // The zero says it wasn't counted before the first day, so history before then stays whole.
            return (account, [AccountBalance(accountID: account.id, date: before, amount: 0)] + values.compactMap { value in
                amount(value).map { AccountBalance(accountID: account.id, date: calendar.startOfDay(for: value.date), amount: $0) }
            })
        }
        let entries = [account(FinancialAccount.propertyPrefix, name, .other) { $0.worth },
                       account(FinancialAccount.owedPrefix, name + " loan", .loan) { $0.owed.map { -$0 } }].compactMap { $0 }
        guard await report(entries) else { return false }
        return updateFeature(PropertyBook.self) { book in
            book.items[FinancialAccount.propertyPrefix + id] = .init(kind, loan: entries.count > 1 ? FinancialAccount.owedPrefix + id : loan)
        }
    }

    /// Reports a value the person entered for a property or its loan. One already entered for that day is replaced.
    func setValue(_ amount: Decimal, of accountID: String, on date: Date) async -> Bool {
        guard var account = rawSnapshot.accounts.first(where: { $0.id == accountID && $0.isEnteredByHand }) else { return false }
        account.balance = amount
        account.asOf = Calendar.current.startOfDay(for: date)
        return await report([(account, [AccountBalance(accountID: account.id, date: account.asOf, amount: amount)])])
    }

    /// Starts a loan typed in by hand against a property that has none.
    func addOwed(_ amount: Decimal, against property: FinancialAccount, on date: Date) async -> Bool {
        let calendar = Calendar.current, day = calendar.startOfDay(for: date)
        guard property.isProperty, let before = calendar.date(byAdding: .day, value: -1, to: day) else { return false }
        let loan = FinancialAccount(id: FinancialAccount.owedPrefix + property.id.dropFirst(FinancialAccount.propertyPrefix.count), name: property.name + " loan",
                                    institution: "Property", kind: .loan, currency: property.currency, balance: -amount, asOf: day)
        guard await report([(loan, [.init(accountID: loan.id, date: before, amount: 0), .init(accountID: loan.id, date: day, amount: -amount)])]) else { return false }
        return setLoan(loan.id, of: property.id)
    }

    @discardableResult
    func setLoan(_ loan: String?, of property: String) -> Bool {
        updateFeature(PropertyBook.self) { $0.items[property, default: .init(.other)].loan = loan }
    }

    /// Removes a property, its values and any loan typed in for it. A linked bank loan stays.
    func removeProperty(_ id: String) async -> Bool {
        let owed = FinancialAccount.owedPrefix + id.dropFirst(FinancialAccount.propertyPrefix.count)
        let hasOwed = rawSnapshot.accounts.contains { $0.id == owed }
        let removed = await changeHistory { (store: LedgerStore) throws -> Void in
            _ = try store.deleteAccount(id)
            if hasOwed { _ = try store.deleteAccount(owed) }
        } != nil
        if removed { updateFeature(PropertyBook.self) { $0.items[id] = nil } }
        return removed
    }

    private func report(_ entries: [(FinancialAccount, [AccountBalance])]) async -> Bool {
        let snapshot = LedgerSnapshot(accounts: entries.map(\.0), balances: entries.flatMap(\.1))
        return await changeHistory { try $0.merge(snapshot, source: ImportSource(.manual, label: "Property")) } != nil
    }
}
