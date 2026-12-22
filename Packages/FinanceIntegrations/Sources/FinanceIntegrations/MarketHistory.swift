import Foundation

/// Explicit user requests only. No credentials, request URLs or provider responses in errors.
public struct MarketHistory: Codable, Equatable, Sendable {
    public struct Close: Codable, Equatable, Sendable, Identifiable {
        public var id: Date { date }
        public let date: Date
        public let price: Decimal
    }
    public let symbol: String
    public let currency: String
    public let prices: [Close]
    public let source: String
    public enum Failure: Error { case invalid, unavailable }
    public func returnRate(from start: Date, to end: Date, calendar: Calendar) -> Decimal? {
        guard start < end, let a = prices.first(where: { calendar.isDate($0.date, inSameDayAs: start) }),
              let b = prices.first(where: { calendar.isDate($0.date, inSameDayAs: end) }), a.date < b.date, a.price > 0 else { return nil }
        return (b.price - a.price) / a.price
    }

    private init(symbol: String, currency: String, source: String, rows: [(String,String)]) throws {
        guard Self.valid(symbol), currency.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil,
              (1...15000).contains(rows.count) else { throw Failure.invalid }
        var seen = Set<Date>()
        self.symbol = symbol
        self.currency = currency
        self.source = source
        self.prices = try rows.map { label, raw in
            guard label.count == 10, label.contains("-"), let date = ImportValue.day(label),
                  Calendar.current.compare(date, to: Date(), toGranularity: .day) != .orderedDescending,
                  seen.insert(date).inserted,
                  raw.range(of: #"^[0-9]{1,10}(\.[0-9]{1,10})?$"#,options: .regularExpression) != nil,
                  let price = Decimal(string: raw, locale: Locale(identifier:"en_US_POSIX")), price > 0 else { throw Failure.invalid }
            return Close(date: date, price: price)
        }.sorted { $0.date < $1.date }
    }
    private static func valid(_ symbol: String) -> Bool {
        symbol.range(of: #"^[A-Z][A-Z0-9.-]{0,14}$"#, options: .regularExpression) != nil
    }
    public static func csv(_ data: Data, currency: String) throws -> Self {
        guard data.count <= 1_000_000, let text = String(data: data, encoding: .utf8) else { throw Failure.invalid }
        let lines = text.split(whereSeparator: \.isNewline)
        guard lines.first?.lowercased() == "date,symbol,currency,close", lines.count <= 15001 else { throw Failure.invalid }
        var symbol: String?
        let rows = try lines.dropFirst().map { line -> (String,String) in
            let cells = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard cells.count == 4, cells[2] == currency, symbol == nil || symbol == cells[1] else { throw Failure.invalid }
            symbol = cells[1]
            return (cells[0],cells[3])
        }
        return try Self(symbol: symbol ?? "", currency: currency, source: "CSV", rows: rows)
    }
    static func daily(_ data: Data, symbol: String) throws -> Self {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
              let meta = object["Meta Data"] as? [String:String], meta["2. Symbol"] == symbol,
              let quotes = object["Time Series (Daily)"] as? [String:[String:String]],
              let last = meta["3. Last Refreshed"], last == quotes.keys.max() else { throw Failure.unavailable }
        return try Self(symbol: symbol, currency: "USD", source: "Alpha Vantage", rows: quotes.map { ($0.key,$0.value["4. close"] ?? "") })
    }

    public static func usDaily(symbol: String, key: String) async throws -> Self {
        guard valid(symbol), symbol.range(of: #"^[A-Z]{1,5}$"#, options: .regularExpression) != nil,
              key.range(of: "^[A-Za-z0-9]{8,64}$", options: .regularExpression) != nil else { throw Failure.invalid }
        var url = URLComponents(string: "https://www.alphavantage.co/query")!
        url.queryItems = [URLQueryItem(name:"function",value:"TIME_SERIES_DAILY"),URLQueryItem(name:"symbol",value:symbol),
                          URLQueryItem(name:"outputsize",value:"compact"), URLQueryItem(name:"apikey",value:key)]
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: NoMarketRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url.url!)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url.url,
                  http.expectedContentLength <= 1_000_000 else { throw Failure.unavailable }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 1_000_000 else { throw Failure.unavailable }
                data.append(byte)
            }
            try Task.checkCancellation()
            return try daily(data, symbol: symbol)
        } catch { throw Failure.unavailable }
    }
}
private final class NoMarketRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
