import Foundation

/// Only the portfolio and payment fields used in the workspace cross the IPC boundary.
struct BankDetails: Encodable {
    struct Status: Decodable {
        struct Item: Decodable {
            let item_id: String
            let billed_products: [String]
            let available_products: [String]?
            let consented_products: [String]?

            // Plaid reports unused products separately from subscriptions. Neither
            // list is evidence of new user consent. Ignore every other product.
            var active: Set<String> { Set(billed_products).intersection(["investments", "liabilities"]) }
            var available: Set<String> {
                Set(available_products ?? []).intersection(["investments", "liabilities"]).subtracting(active)
            }
            var consented: Set<String> { Set(consented_products ?? []) }
            var missing: Set<String> { available.subtracting(consented) }
        }
        let item: Item
    }
    struct Portfolio: Codable {
        struct Holding: Codable {
            let account_id, security_id: String
            let iso_currency_code, institution_price_as_of: String?
            let quantity, institution_price, institution_value, cost_basis: Decimal?
        }
        struct Security: Codable {
            let security_id: String
            let ticker_symbol, name: String?
        }
        let securities: [Security]
        let holdings: [Holding]
    }
    struct Trade: Codable {
        let investment_transaction_id, account_id, date, type: String
        let subtype, iso_currency_code, security_id, cancel_transaction_id: String?
        let amount: Decimal
    }
    struct Activity: Decodable {
        let investment_transactions: [Trade]
        let total_investment_transactions: Int
    }
    struct Loans: Decodable {
        struct Values: Decodable {
            let credit, mortgage, student: [Line]?
        }
        struct Line: Codable {
            struct Rate: Codable {
                let apr_type: String
                let apr_percentage: Decimal?
            }
            struct Interest: Codable { let percentage: Decimal? }
            let account_id: String?
            let aprs: [Rate]?
            let interest_rate_percentage, minimum_payment_amount, next_monthly_payment: Decimal?
            let interest_rate: Interest?
            let next_payment_due_date: String?
        }
        let liabilities: Values
    }
    var portfolio: Portfolio?
    var trades: [Trade]?
    var terms: [Loans.Line]?
    var incomplete = false

    static func read(_ api: BankAPI, item: BankState.Item) async throws -> Data {
        let body = ["access_token": item.access_token]
        let status: Status = try await api.post(.status, body)
        guard status.item.item_id == item.item_id else { throw BankFailure("UPSTREAM_ERROR") }
        let enabled = status.item.active
        var result = Self()
        result.incomplete = enabled.isEmpty
        if enabled.contains("liabilities") {
            do {
                let loans: Loans = try await api.post(.liabilities, body)
                let values = loans.liabilities
                result.terms = (values.credit ?? []) + (values.mortgage ?? []) + (values.student ?? [])
            } catch { try Task.checkCancellation(); result.incomplete = true }
        }
        if enabled.contains("investments") {
            do {
                try Task.checkCancellation()
                result.portfolio = try await api.post(.holdings, body)
                result.trades = try await trades(api, item)
            } catch { try Task.checkCancellation(); result.incomplete = true }
        }
        try Task.checkCancellation()
        return try JSONEncoder().encode(result)
    }

    private static func trades(_ api: BankAPI, _ item: BankState.Item) async throws -> [Trade] {
        let format = DateFormatter()
        format.calendar = Calendar(identifier: .gregorian)
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        let today = Date()
        guard let first = format.calendar.date(byAdding: .day, value: -364, to: today) else { throw BankFailure("BAD_REQUEST") }
        var records: [Trade] = [], ids = Set<String>()
        var total: Int?
        repeat {
            try Task.checkCancellation()
            let page: Activity = try await api.post(.activity, ["access_token": item.access_token,
                "start_date": format.string(from: first), "end_date": format.string(from: today),
                "options": ["count": 500, "offset": records.count]])
            let count = page.total_investment_transactions
            guard (0...10000).contains(count), total == nil || total == count,
                  count == 0 || !page.investment_transactions.isEmpty else { throw BankFailure("UPSTREAM_ERROR") }
            total = count
            for row in page.investment_transactions {
                guard ids.insert(row.investment_transaction_id).inserted else { throw BankFailure("UPSTREAM_ERROR") }
                records.append(row)
            }
            guard records.count <= count else { throw BankFailure("UPSTREAM_ERROR") }
            if count == records.count { return records }
        } while true
    }
}
