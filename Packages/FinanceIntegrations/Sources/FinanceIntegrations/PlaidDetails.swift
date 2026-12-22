import FinanceCore
import Foundation

public struct InvestmentEvent: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let date: Date
    public let name, currency: String
    public let cash: Decimal
    public var symbol: String?
    public var kind: String?
}

public struct AccountDetails: Sendable {
    public var positions: [String: [Position]] = [:]
    public var events: [String: [InvestmentEvent]] = [:]
    public var terms: [DebtTerms] = []
    public var incomplete = false
}

extension PlaidClient {
    /// Opted-in bank sync only. Resolve the same link-scoped keys used by transaction imports.
    public func details(linkID: String, mapping: [String: String], accounts: [FinancialAccount]) async throws -> AccountDetails {
        let data: DetailReply = try await post(.wealth, linkID: linkID)
        return try data.project(linkID, mapping: mapping, accounts: accounts)
    }
}

struct DetailReply: Decodable {
    struct Portfolio: Decodable {
        struct Security: Decodable { let security_id: String; let ticker_symbol, name: String? }
        struct Holding: Decodable {
            let account_id, security_id: String
            let iso_currency_code, institution_price_as_of: String?
            let quantity, institution_price, institution_value, cost_basis: Decimal?
        }
        let securities: [Security]
        let holdings: [Holding]
    }
    struct Trade: Decodable {
        let account_id, investment_transaction_id, date, type: String
        let cancel_transaction_id, subtype, iso_currency_code, security_id: String?
        let amount: Decimal
    }
    struct Loan: Decodable {
        struct Rate: Decodable { let apr_type: String; let apr_percentage: Decimal? }
        struct Interest: Decodable { let percentage: Decimal? }
        let account_id, next_payment_due_date: String?
        let aprs: [Rate]?
        let minimum_payment_amount, next_monthly_payment, interest_rate_percentage: Decimal?
        let interest_rate: Interest?
    }
    let portfolio: Portfolio?
    let trades: [Trade]?
    let terms: [Loan]?
    let incomplete: Bool

    func project(_ link: String, mapping: [String: String], accounts: [FinancialAccount]) throws -> AccountDetails {
        let byID = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { a,_ in a })
        func account(_ id: String) -> FinancialAccount? {
            mapping[ImportValue.id("plaid", link, id)].flatMap { byID[$0] }
        }
        var result = AccountDetails()
        result.incomplete = incomplete || (portfolio == nil && terms == nil)
        var duplicateTerms = Set<String>()
        for loan in terms ?? [] {
            guard let raw = loan.account_id, let owner = account(raw), [.credit,.loan].contains(owner.kind) else { continue }
            guard !duplicateTerms.contains(owner.id), !result.terms.contains(where: { $0.accountID == owner.id }) else {
                result.terms.removeAll { $0.accountID == owner.id }
                duplicateTerms.insert(owner.id)
                result.incomplete = true
                continue
            }
            let rates = Set((loan.aprs ?? []).filter { $0.apr_type == "purchase_apr" }.compactMap(\.apr_percentage))
            guard rates.count <= 1, let rate = rates.first ?? loan.interest_rate_percentage ?? loan.interest_rate?.percentage,
                  (0...100).contains(rate), let payment = loan.minimum_payment_amount ?? loan.next_monthly_payment,
                  CurrencyPrecision.isExact(payment, currency: owner.currency), payment > 0 else {
                if owner.balance < 0 { result.incomplete = true }
                continue
            }
            let due = loan.next_payment_due_date.flatMap(ImportValue.day).map { Calendar.current.component(.day, from: $0) }
            result.terms.append(DebtTerms(accountID: owner.id, apr: rate, minimumPayment: payment, dueDay: due))
        }
        for id in mapping.values where byID[id]?.kind == .investment {
            if portfolio != nil { result.positions[id] = [] }
            if trades != nil { result.events[id] = [] }
        }
        let names = Dictionary((portfolio?.securities ?? []).map { ($0.security_id, $0.ticker_symbol ?? $0.name ?? "") },
                                   uniquingKeysWith: { first,_ in first })
        if let portfolio {
            let duplicates = Set(Dictionary(grouping: portfolio.holdings, by: {
                ImportValue.id("holding", $0.account_id, $0.security_id)
            }).filter { $0.value.count > 1 }.keys)
            for row in portfolio.holdings {
                try Task.checkCancellation()
                guard let owner = account(row.account_id), owner.kind == .investment else { continue }
                let key = ImportValue.id("holding", owner.id, row.security_id)
                guard row.iso_currency_code?.uppercased() == owner.currency.uppercased(),
                      let price = row.institution_price, let total = row.institution_value, let units = row.quantity,
                      let day = row.institution_price_as_of.flatMap(ImportValue.day), !duplicates.contains(ImportValue.id("holding", row.account_id, row.security_id)),
                      Calendar.current.compare(day, to: Date(), toGranularity: .day) != .orderedDescending,
                      let item = Position(id: key, accountID: owner.id, symbol: names[row.security_id] ?? "",
                                          currency: owner.currency, units: units, price: price, basis: row.cost_basis,
                                          date: day, reported: total) else {
                    result.incomplete = true
                    continue
                }
                result.positions[owner.id, default: []].append(item)
            }
        }
        let cancelled = Set((trades ?? []).compactMap(\.cancel_transaction_id))
        for trade in trades ?? [] where trade.cancel_transaction_id == nil && !cancelled.contains(trade.investment_transaction_id) {
            guard let owner = account(trade.account_id), owner.kind == .investment else { continue }
            guard trade.iso_currency_code?.uppercased() == owner.currency.uppercased(),
                  let date = ImportValue.day(trade.date), abs(trade.amount) <= 1_000_000_000_000_000 else {
                result.incomplete = true
                continue
            }
            let key = ImportValue.id("trade", owner.id, trade.investment_transaction_id)
            let label = trade.subtype ?? trade.type
            result.events[owner.id]?.append(InvestmentEvent(id: key, date: date, name: label,
                currency: owner.currency.uppercased(), cash: CurrencyPrecision.rounded(-trade.amount, currency: owner.currency),
                symbol: trade.security_id.flatMap { names[$0] }, kind: trade.type))
        }
        return result
    }
}
