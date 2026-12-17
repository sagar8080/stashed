import CryptoKit
import Foundation

struct BankLinkSession: Decodable {
    struct Session: Decodable {
        struct Results: Decodable { let item_add_results: [Candidate]? }
        let results: Results?
    }
    struct Candidate: Decodable {
        struct Institution: Decodable { let institution_id: String? }
        let public_token: String
        let institution: Institution?
        let accounts: [BankIdentity]?
    }
    let link_sessions: [Session]?
    var results: [Candidate] { (link_sessions ?? []).flatMap { $0.results?.item_add_results ?? [] } }
}

/// Account IDs can change across relinks. Use persistent IDs when supplied,
/// plus the institution, normalized name, mask and kind available in Link.
/// Different cards at one institution need independent connections.
struct BankIdentity: Decodable {
    let persistent_account_id: String?
    let name: String?
    let mask: String?
    let type: String?
    let subtype: String?

    static func marks(_ institution: String?, _ accounts: [Self]) throws -> Set<Data> {
        guard let institution, !institution.isEmpty else { return [] }
        var marks: Set<Data> = []
        func record(_ fields: [String]) throws {
            marks.insert(Data(SHA256.hash(data: try JSONEncoder().encode(fields))))
        }
        for account in accounts {
            if let persistent = account.persistent_account_id, !persistent.isEmpty {
                try record([institution, persistent])
            }
            if let name = account.name, let mask = account.mask, !mask.isEmpty {
                let normalized = name.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !normalized.isEmpty {
                    try record([institution, normalized, mask, account.type ?? "", account.subtype ?? ""])
                }
            }
        }
        return marks
    }
}

/// Decode private metadata separately. Only the explicit projections below
/// may be encoded for the caller, even if Plaid adds fields to a response.
struct BankAccounts: Decodable {
    struct Item: Decodable {
        let item_id: String
        let institution_id: String
        let institution_name: String?
    }
    struct Row: Decodable {
        let identity: BankIdentity
        let account: Account
        init(from decoder: any Decoder) throws {
            identity = try BankIdentity(from: decoder)
            account = try Account(from: decoder)
        }
    }
    let item: Item
    let accounts: [Row]

    struct Account: Codable {
        struct Balances: Codable {
            let current: Decimal?
            let iso_currency_code: String?
            let unofficial_currency_code: String?
        }
        let account_id: String
        let name: String
        let mask: String?
        let type: String
        let subtype: String?
        let balances: Balances
    }

    func response(handle: String, institutionName: String) throws -> Data {
        struct Output: Encodable {
            let item: [String: String]
            let accounts: [Account]
        }
        let alias = ["item_id": handle, "institution_id": item.institution_id, "institution_name": institutionName]
        return try JSONEncoder().encode(Output(item: alias, accounts: accounts.map(\.account)))
    }
}

struct BankSyncPage: Codable {
    struct Row: Codable {
        // Forward only the transaction hints the ledger understands. Do not pass
        // through new free-form upstream fields or fail an entire update on them.
        enum Code: String, Codable {
            case adjustment, atm, cash, cashback, cheque, interest, payment, purchase, refund, transfer
            case bankCharge = "bank charge", billPayment = "bill payment", cashAdvance = "cash advance"
            case directDebit = "direct debit", lateFee = "late fee", membershipFee = "membership fee"
            case returnedItemFee = "returned item fee", standingOrder = "standing order"
            case unknown

            init(from decoder: Decoder) throws {
                self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
            }
        }
        struct Category: Codable {
            enum Confidence: String, Codable {
                case veryHigh = "VERY_HIGH", high = "HIGH", medium = "MEDIUM", low = "LOW", unknown = "UNKNOWN"
                init(from decoder: Decoder) throws {
                    self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
                }
            }
            let primary: String?
            let detailed: String?
            let confidence_level: Confidence?
        }
        let account_id: String
        let transaction_id: String
        let pending_transaction_id: String?
        let amount: Decimal
        let pending: Bool
        let name: String
        let merchant_name: String?
        let iso_currency_code: String?
        let unofficial_currency_code: String?
        let date: String
        let transaction_code: Code?
        let personal_finance_category: Category?
    }
    struct Removal: Codable {
        let transaction_id: String
        let account_id: String?
    }
    let added: [Row]
    let modified: [Row]
    let removed: [Removal]
    let has_more: Bool
    let next_cursor: String
    let transactions_update_status: String?
}

/// Decode Plaid metadata in the helper. No raw error, Item ID or request ID crosses XPC.
struct BankActivityStatus: Decodable {
    struct Item: Decodable {
        struct Issue: Decodable {}
        let item_id: String
        let error: Issue?
    }
    struct Status: Decodable {
        struct Activity: Decodable {
            let last_successful_update: String?
            let last_failed_update: String?
        }
        let transactions: Activity?
    }
    let item: Item
    let status: Status?

    func redacted() throws -> Data {
        struct Result: Encodable {
            let success: Date?
            let failure: Date?
            let needsAttention: Bool
        }
        func parse(_ value: String?) -> Date? {
            guard let value else { return nil }
            let parser = ISO8601DateFormatter()
            if let date = parser.date(from: value) { return date }
            parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return parser.date(from: value)
        }
        let updates = status?.transactions
        return try JSONEncoder().encode(Result(success: parse(updates?.last_successful_update),
            failure: parse(updates?.last_failed_update), needsAttention: item.error != nil))
    }
}
