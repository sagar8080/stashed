import FinanceCore
import Foundation

/// Requests include all accounts. Keep each window within SimpleFIN Bridge’s recommended 45 days.
public struct SimpleFINProvider: FinancialDataProvider, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "SimpleFINProvider" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["id": id]) }
    public let id = "simplefin"
    private let base: URL
    private let authorization: String
    private let session: URLSession

    public init(accessURL: String) throws {
        try self.init(accessURL: accessURL, session: Self.makeSession())
    }

    init(accessURL: String, session: URLSession) throws {
        guard var parts = Self.httpsParts(accessURL), let user = parts.user, !user.isEmpty,
              let password = parts.password, !password.isEmpty, !user.contains(":") else { throw ProviderError.invalidCredentials }
        parts.user = nil
        parts.password = nil
        guard let endpoint = parts.url else { throw ProviderError.invalidCredentials }
        base = endpoint
        authorization = "Basic " + Data((user + ":" + password).utf8).base64EncodedString()
        self.session = session
    }

    /// The result contains a secret and belongs in the Keychain as soon as the one-time claim succeeds.
    public static func claim(setupToken: String) async throws -> String {
        try await claim(setupToken: setupToken, session: makeSession())
    }

    static func claim(setupToken: String, session: URLSession) async throws -> String {
        guard setupToken.utf8.count <= 65_536 else { throw ProviderError.invalidToken }
        let token = setupToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.utf8.count <= 32_768, let data = Data(base64Encoded: token), let string = String(data: data, encoding: .utf8),
              let parts = httpsParts(string), parts.user == nil, parts.password == nil, let url = parts.url else {
            throw ProviderError.invalidToken
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("0", forHTTPHeaderField: "Content-Length")
        let (responseData, status) = try await send(request, session: session, limit: 16_384)
        guard status == 200, let result = String(data: responseData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { throw ProviderError.claimFailed }
        do { _ = try SimpleFINProvider(accessURL: result, session: session) }
        catch { throw ProviderError.claimFailed }
        return result
    }

    public func fetchAccounts() async throws -> [FinancialAccount] {
        try await request([URLQueryItem(name: "balances-only", value: "1")]).accounts
    }

    public func fetchBalances() async throws -> [AccountBalance] {
        try await request([URLQueryItem(name: "balances-only", value: "1")]).balances
    }

    public func fetchTransactions(accountID: String, from: Date, to: Date) async throws -> [LedgerTransaction] {
        try await fetchSnapshot(from: from, to: to).transactions.filter { $0.accountID == accountID }
    }

    public func fetchSnapshot(from: Date, to: Date) async throws -> LedgerSnapshot {
        let duration = to.timeIntervalSince(from)
        guard duration > 0, duration <= 90 * 86_400 else { throw ProviderError.invalidWindow }
        guard var start = Int64(exactly: floor(from.timeIntervalSince1970)),
              let end = Int64(exactly: ceil(to.timeIntervalSince1970)) else { throw ProviderError.invalidWindow }
        var accounts: [String: FinancialAccount] = [:]
        var transactions: [String: LedgerTransaction] = [:]
        var balances: [String: [Date: AccountBalance]] = [:]
        while start < end {
            let windowEnd = start + min(end - start, 45 * 86_400)
            let parameters = [
                URLQueryItem(name: "start-date", value: String(start)),
                URLQueryItem(name: "end-date", value: String(windowEnd))
            ]
            let page = try await request(parameters)
            for account in page.accounts where account.asOf >= (accounts[account.id]?.asOf ?? .distantPast) {
                accounts[account.id] = account
            }
            for item in page.transactions where item.date >= from && item.date < to {
                if let prior = transactions[item.id], prior.amount != item.amount || prior.date != item.date {
                    throw ProviderError.badResponse
                }
                transactions[item.id] = item
            }
            for balance in page.balances {
                if let prior = balances[balance.accountID]?[balance.date], prior.amount != balance.amount {
                    throw ProviderError.badResponse
                }
                balances[balance.accountID, default: [:]][balance.date] = balance
            }
            start = windowEnd
        }
        return LedgerSnapshot(accounts: accounts.values.sorted { $0.id < $1.id },
                              transactions: transactions.values.sorted { ($0.date, $0.id) < ($1.date, $1.id) },
                              balances: balances.values.flatMap(\.values).sorted { ($0.date, $0.accountID) < ($1.date, $1.accountID) })
    }

    private func request(_ parameters: [URLQueryItem]) async throws -> LedgerSnapshot {
        guard var components = URLComponents(url: base.appendingPathComponent("accounts"), resolvingAgainstBaseURL: false) else {
            throw ProviderError.invalidCredentials
        }
        components.queryItems = parameters + [URLQueryItem(name: "version", value: "2")]
        guard let url = components.url else { throw ProviderError.invalidCredentials }
        var request = URLRequest(url: url)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, status) = try await Self.send(request, session: session, limit: 16 * 1024 * 1024)
        switch status {
        case 200: break
        case 401, 403: throw ProviderError.invalidCredentials
        case 402: throw ProviderError.paymentRequired
        case 429: throw ProviderError.rateLimited
        default: throw ProviderError.badResponse
        }
        let response: AccountSet
        do { response = try JSONDecoder().decode(AccountSet.self, from: data) }
        catch { throw ProviderError.badResponse }
        return try response.snapshot(server: base.absoluteString)
    }

    /// The posting day, at local noon. Bridges send the day as a time in UTC, often midnight, which read
    /// as an instant falls on the evening before anywhere west of Greenwich.
    static func postingDay(_ epoch: TimeInterval) -> Date {
        let instant = Date(timeIntervalSince1970: epoch)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = utc.dateComponents([.year, .month, .day], from: instant)
        return ImportValue.day(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1) ?? instant
    }

    private static func httpsParts(_ input: String) -> URLComponents? {
        guard input.utf8.count <= 16_384, let parts = URLComponents(string: input), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.fragment == nil, parts.query == nil else { return nil }
        return parts
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 90
        return URLSession(configuration: config)
    }

    static func send(_ request: URLRequest, session: URLSession, limit: Int) async throws -> (Data, Int) {
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: SimpleFINRedirectPolicy())
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw ProviderError.badResponse }
            guard http.statusCode == 200 else { return (Data(), http.statusCode) }
            guard response.expectedContentLength <= Int64(limit) else { throw ProviderError.badResponse }
            var body = Data()
            if response.expectedContentLength > 0 { body.reserveCapacity(Int(response.expectedContentLength)) }
            for try await byte in bytes {
                if body.count.isMultiple(of: 16_384) { try Task.checkCancellation() }
                guard body.count < limit else { throw ProviderError.badResponse }
                body.append(byte)
            }
            return (body, http.statusCode)
        } catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch let error as ProviderError { throw error }
        catch { throw ProviderError.network } // Network errors can contain the one-time claim URL.
    }
}

final class SimpleFINRedirectPolicy: NSObject, URLSessionTaskDelegate {
    // Accept a canonical trailing slash for the exact endpoint. A claim token is scoped
    // to its POST URL, and a bank feed's credentials must never move to another route.
    static func redirected(original: URLRequest, proposed: URLRequest) -> URLRequest? {
        guard let source = original.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }),
              let targetURL = proposed.url,
              let target = URLComponents(url: targetURL, resolvingAgainstBaseURL: false),
              source.scheme?.lowercased() == "https", target.scheme?.lowercased() == "https",
              let host = source.host, target.host?.lowercased() == host.lowercased(),
              (target.port ?? 443) == (source.port ?? 443), target.user == nil, target.password == nil,
              target.fragment == nil, original.httpMethod == proposed.httpMethod,
              source.percentEncodedQuery == target.percentEncodedQuery else { return nil }
        let path = source.percentEncodedPath, destination = target.percentEncodedPath
        guard path == destination || path + "/" == destination || destination + "/" == path else { return nil }
        var safe = original
        safe.url = targetURL
        safe.setValue(nil, forHTTPHeaderField: "Referer")
        return safe
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(task.originalRequest.flatMap { Self.redirected(original: $0, proposed: request) })
    }
}

private struct AccountSet: Decodable {
    struct Message: Decodable {
        let code: String?
        // Display locally authored messages. Providers can include credentials, URLs or
        // institution-specific account details in free-form diagnostics.
        var displayText: String {
            switch code {
            case "gen.auth": "SimpleFIN could not authenticate this feed. Reconnect your account."
            case "con.auth": "A bank connection needs attention. Check your connections with your SimpleFIN provider."
            case "act.missingdata": "SimpleFIN returned an incomplete transaction history. Try syncing again later."
            case "act.failed": "SimpleFIN could not retrieve an account. Try syncing again later."
            default: AccountSet.connectionIssue
            }
        }
    }

    static let connectionIssue = "SimpleFIN reported a connection issue. Check your bank connections and try again."
    struct Organization: Decodable { let id: String?; let name: String?; let domain: String? }
    struct Connection: Decodable { let conn_id: String; let name: String }
    struct Account: Decodable {
        let id: String
        let name: String
        let currency: String
        let balance: String
        let balanceDate: Double
        let org: Organization?
        let connectionID: String?
        let connectionName: String?
        let transactions: [Transaction]?

        enum CodingKeys: String, CodingKey {
            case id, name, currency, balance, org, transactions
            case balanceDate = "balance-date", connectionID = "conn_id", connectionName = "conn_name"
        }
    }
    struct Transaction: Decodable {
        let id: String
        let posted: Double
        let amount: String
        let description: String
        let pending: Bool?
    }

    let accounts: [Account]
    let errlist: [Message]?
    let errors: [String]?
    let connections: [Connection]?

    func snapshot(server: String) throws -> LedgerSnapshot {
        if !(errlist ?? []).isEmpty || !(errors ?? []).isEmpty {
            let messages = (errlist ?? []).prefix(6).map(\.displayText)
            throw ProviderError.providerMessage(messages.isEmpty ? Self.connectionIssue : Array(Set(messages)).sorted().joined(separator: "\n"))
        }
        let connectionNames = Dictionary((connections ?? []).map { ($0.conn_id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var result = LedgerSnapshot()
        var accountIDs = Set<String>()
        for account in accounts {
            guard !account.id.isEmpty, !account.currency.isEmpty, let amount = ImportValue.decimal(account.balance) else {
                throw ProviderError.badResponse
            }
            let identity = account.connectionID ?? account.org?.id ?? account.org?.domain ?? ""
            let accountID = ImportValue.id("simplefin", server, identity, account.id)
            guard accountIDs.insert(accountID).inserted else { throw ProviderError.badResponse }
            let institution = account.connectionName ?? account.connectionID.flatMap { connectionNames[$0] }
                ?? account.org?.name ?? account.org?.domain ?? "SimpleFIN"
            let asOf = Date(timeIntervalSince1970: account.balanceDate)
            let name = account.name.lowercased()
            let kind: AccountKind = if name.contains("saving") || name.split(whereSeparator: { !$0.isLetter }).contains("hysa") { .savings }
                else if name.contains("checking") { .checking }
                else if name.contains("credit card") { .credit }
                else if name.contains("loan") || name.contains("mortgage") { .loan }
                else if name.contains("investment") || name.contains("brokerage") { .investment }
                else { .other }
            try ImportValue.checkBankAmount(amount, currency: account.currency, kind: kind)
            result.accounts.append(FinancialAccount(id: accountID, name: account.name, institution: institution, kind: kind,
                                                    currency: account.currency, balance: amount, asOf: asOf))
            result.balances.append(AccountBalance(accountID: accountID, date: asOf, amount: amount))
            var transactionIDs = Set<String>()
            for item in account.transactions ?? [] where item.pending != true {
                guard item.posted > 0, !item.id.isEmpty, transactionIDs.insert(item.id).inserted,
                      let value = ImportValue.decimal(item.amount) else { throw ProviderError.badResponse }
                try ImportValue.checkBankAmount(value, currency: account.currency, kind: kind)
                result.transactions.append(LedgerTransaction(id: ImportValue.id("simplefin-tx", accountID, item.id), accountID: accountID,
                    date: SimpleFINProvider.postingDay(item.posted), merchant: item.description, amount: value,
                    category: MerchantCategorizer.category(merchant: item.description, amount: value)))
            }
        }
        return result
    }
}
