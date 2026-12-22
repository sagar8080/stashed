import Foundation

/// A home, a car or anything else owned, and a loan typed in against it, are ordinary accounts whose
/// balances only the person reports. Nothing posts to them and nothing looks their value up, so each
/// value holds until the next one the person enters.
extension FinancialAccount {
    public static let propertyPrefix = "manual-property-"
    public static let owedPrefix = "manual-owed-"

    public var isProperty: Bool { id.hasPrefix(Self.propertyPrefix) }
    /// A property, or a loan against one that the person keeps up to date by hand.
    public var isEnteredByHand: Bool { isProperty || id.hasPrefix(Self.owedPrefix) }
}

/// The values a person entered for property, on any day. A first value of zero says it wasn't counted before then.
struct EnteredValues: Sendable {
    private var reports: [String: [AccountBalance]] = [:]
    var ids: Set<String> { Set(reports.keys) }

    init(_ accounts: [FinancialAccount], balances: [AccountBalance]) {
        let entered = accounts.filter(\.isEnteredByHand)
        guard !entered.isEmpty else { return }
        let ids = Set(entered.map(\.id))
        for balance in balances where ids.contains(balance.accountID) { reports[balance.accountID, default: []].append(balance) }
        for account in entered {
            // The account's own balance comes last, so it wins a tie on the same moment.
            let all = (reports[account.id] ?? []) + [AccountBalance(accountID: account.id, date: account.asOf, amount: account.balance)]
            reports[account.id] = all.enumerated().sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }.map(\.element)
        }
    }

    /// The last value entered by `date`. Nil when nothing was, unless the first value says it wasn't counted yet.
    func value(of id: String, at date: Date) -> AccountBalance? {
        guard let all = reports[id], let first = all.first else { return nil }
        if let last = all.last(where: { $0.date <= date }) { return last }
        return first.amount == 0 ? AccountBalance(accountID: id, date: date, amount: 0) : nil
    }
}
