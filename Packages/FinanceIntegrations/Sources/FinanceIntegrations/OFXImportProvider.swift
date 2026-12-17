import FinanceCore
import Foundation

public struct OFXImportProvider: StatementProvider {
    public let id = "ofx"
    public let snapshot: LedgerSnapshot
    public private(set) var intervals: [StatementInterval] = []

    public init(data: Data) throws {
        try self.init(data: data, elementLimit: StatementLimits.xmlElements)
    }

    init(data: Data, elementLimit: Int, forReview: Bool = false) throws {
        let document = try OFXDocument.parse(data, elementLimit: elementLimit)
        let signon = document.descendants("SONRS").first
        let organization = signon?.child("FI")?.value("ORG")
        let institutionID = signon?.child("FI")?.value("FID") ?? organization ?? ""
        let statements = document.descendants("STMTRS") + document.descendants("CCSTMTRS")
        guard !statements.isEmpty, document.descendants("INVSTMTRS").isEmpty else {
            throw ProviderError.invalidStatement("Choose an OFX bank or credit card statement.")
        }
        var accounts: [FinancialAccount] = [], balances: [AccountBalance] = [], transactions: [LedgerTransaction] = []
        for statement in statements {
            let credit = statement.name == "CCSTMTRS"
            guard let source = statement.child(credit ? "CCACCTFROM" : "BANKACCTFROM"),
                  let number = source.value("ACCTID"), let currency = statement.value("CURDEF"),
                  let ledger = statement.child("LEDGERBAL"), let amount = ledger.value("BALAMT").flatMap(ImportValue.decimal),
                  let asOf = ledger.value("DTASOF").flatMap(Self.timestamp) else {
                throw ProviderError.invalidStatement("The OFX statement is missing its account, currency or dated ledger balance.")
            }
            guard forReview || CurrencyPrecision.isExact(amount, currency: currency) else {
                throw ProviderError.invalidStatement(CardStatementPreview.precisionIssue)
            }
            let transactionList = statement.child("BANKTRANLIST")
            for scope in [statement, ledger, transactionList].compactMap({ $0 }) {
                try Self.checkCurrency(of: scope, home: currency)
            }
            let institution = organization ?? source.value("BANKID") ?? "Statement import"
            let kind: AccountKind = switch source.value("ACCTTYPE")?.uppercased() {
            case "CHECKING": .checking
            case "SAVINGS", "MONEYMRKT", "CD": .savings
            case "CREDITLINE": .credit
            default: credit ? .credit : .other
            }
            let accountID = ImportValue.id("ofx", institutionID, source.value("BANKID") ?? "", source.value("BRANCHID") ?? "",
                                           source.name, number, currency)
            let account = FinancialAccount(id: accountID, name: "\(kind.rawValue.capitalized) • \(number.suffix(4))",
                                          institution: institution, kind: kind, currency: currency,
                                          balance: amount, asOf: asOf)
            if let first = transactionList?.value("DTSTART").flatMap(Self.timestamp),
               let last = transactionList?.value("DTEND").flatMap(Self.timestamp), first <= last, first <= asOf {
                intervals.append(.init(accountID: accountID, firstDay: first, lastDay: min(last, asOf)))
            }
            accounts.append(account)
            balances.append(AccountBalance(accountID: accountID, date: asOf, amount: amount))
            for row in transactionList?.children.filter({ $0.name == "STMTTRN" }) ?? [] {
                try Self.checkCurrency(of: row, home: currency)
                guard row.value("CORRECTFITID") == nil else {
                    throw ProviderError.invalidStatement("This OFX statement contains transaction corrections that require reconciliation.")
                }
                guard let fitID = row.value("FITID"), let amount = row.value("TRNAMT").flatMap(ImportValue.decimal),
                      let date = row.value("DTPOSTED").flatMap(Self.timestamp) else {
                    throw ProviderError.invalidStatement("An OFX transaction is missing its id, amount or posting date.")
                }
                guard forReview || CurrencyPrecision.isExact(amount, currency: currency) else {
                    throw ProviderError.invalidStatement(CardStatementPreview.precisionIssue)
                }
                let merchant = row.value("NAME") ?? row.value("MEMO") ?? row.value("TRNTYPE") ?? "Transaction"
                let type = row.value("TRNTYPE")?.uppercased() ?? ""
                let category: String
                if type == "XFER" { category = "Transfer" }
                else if credit, amount > 0 {
                    category = CardValues.category(merchant: merchant, type: type, supplied: "", amount: amount)
                } else { category = MerchantCategorizer.category(merchant: merchant, amount: amount) }
                transactions.append(LedgerTransaction(id: ImportValue.id("ofx-tx", accountID, fitID), accountID: accountID,
                                                      date: date, merchant: merchant, amount: amount, category: category))
            }
        }
        var result = LedgerSnapshot(accounts: accounts, transactions: transactions, balances: balances)
        result.statementIntervals = intervals.isEmpty ? nil : intervals
        snapshot = result
    }

    /// CURRENCY denotes an unconverted amount and applies within its aggregate.
    /// ORIGCURRENCY is informational: the institution already converted the posted amount.
    private static func checkCurrency(of scope: OFXNode, home: String) throws {
        guard let currency = scope.child("CURRENCY") else { return }
        guard currency.value("CURSYM")?.caseInsensitiveCompare(home) == .orderedSame,
              currency.value("CURRATE").flatMap(ImportValue.decimal) == 1 else {
            throw ProviderError.invalidStatement("This OFX statement includes unconverted amounts. Export it in the account’s currency.")
        }
    }

    // OFX timestamps are GMT unless a numeric offset is supplied. A date without
    // a time means midnight GMT. Retain observation times to order same-day balances.
    private static let datePattern = try! NSRegularExpression(
        pattern: #"^([0-9]{4})([0-9]{2})([0-9]{2})(?:([0-9]{2})([0-9]{2})([0-9]{2})(?:\.([0-9]{1,9}))?)?(?:\s*\[([+-]?[0-9]{1,2}(?:\.[0-9]{1,2})?)(?::[^\]]+)?\])?$"#
    )

    private static func timestamp(_ source: String) -> Date? {
        let text = source as NSString
        guard let match = datePattern.firstMatch(in: source, range: NSRange(location: 0, length: text.length)) else { return nil }
        func field(_ index: Int) -> String? {
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : text.substring(with: range)
        }
        let offset = field(8).flatMap(Double.init) ?? 0
        guard let zone = TimeZone(secondsFromGMT: Int((offset * 3600).rounded())) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let second = field(6).flatMap(Int.init) ?? 0
        guard second <= 60 else { return nil }
        let components = DateComponents(year: field(1).flatMap(Int.init), month: field(2).flatMap(Int.init),
            day: field(3).flatMap(Int.init), hour: field(4).flatMap(Int.init) ?? 0, minute: field(5).flatMap(Int.init) ?? 0,
            second: min(second, 59))
        guard components.isValidDate(in: calendar), let instant = calendar.date(from: components) else { return nil }
        _ = instant
        // A posting date is a day, not an instant. Read as an instant in the bank's zone it can land on the
        // day before in yours, and so in the month before. The day as written is kept, at local noon like
        // every other statement row.
        return ImportValue.day(year: components.year ?? 0, month: components.month ?? 0, day: components.day ?? 0)
    }
}

private final class OFXNode {
    let name: String
    var text = ""
    var children: [OFXNode] = []

    init(_ name: String) { self.name = name }
    func child(_ name: String) -> OFXNode? { children.first { $0.name == name } }
    func value(_ key: String) -> String? {
        guard let value = child(key)?.text.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
    func descendants(_ key: String) -> [OFXNode] {
        children.flatMap { child in child.name == key ? [child] : child.descendants(key) }
    }
}

private final class OFXDocument: NSObject, XMLParserDelegate {
    private let root = OFXNode("")
    private var ancestors: [OFXNode] = []
    private var invalid = false
    private var tooLarge = false
    private var elementCount = 0
    private let elementLimit: Int

    private init(elementLimit: Int) { self.elementLimit = elementLimit }

    static func parse(_ data: Data, elementLimit: Int) throws -> OFXNode {
        let text = try ImportValue.statementText(data)
        guard let start = text.range(of: "<OFX>", options: .caseInsensitive),
              text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil else {
            throw ProviderError.invalidStatement("The file does not contain a supported OFX statement.")
        }
        let source = String(text[start.lowerBound...])
        let parser = XMLParser(data: Data(try closeSGMLFields(source).utf8))
        let document = OFXDocument(elementLimit: elementLimit)
        document.ancestors = [document.root]
        parser.delegate = document
        parser.shouldResolveExternalEntities = false
        let parsed = parser.parse()
        try Task.checkCancellation()
        if document.tooLarge { throw StatementLimits.tableError }
        guard parsed, !document.invalid, document.ancestors.count == 1 else {
            throw ProviderError.invalidStatement("The OFX statement has invalid or incomplete tags.")
        }
        return document.root
    }

    // OFX 1.x SGML permits unclosed scalar tags. The XML form already closes them.
    private static func closeSGMLFields(_ source: String) throws -> String {
        let regex = try NSRegularExpression(pattern: #"<([A-Za-z][A-Za-z0-9_.-]*)>([^<]+)(?=<)"#)
        let string = source as NSString
        let range = NSRange(location: 0, length: string.length)
        let result = NSMutableString()
        var offset = 0
        var count = 0
        var exceeded = false
        regex.enumerateMatches(in: source, range: range) { match, _, stop in
            guard let match else { return }
            count += 1
            guard count <= StatementLimits.xmlElements, match.range(at: 1).length <= 128,
                  match.range(at: 2).length <= StatementLimits.fieldBytes, !Task.isCancelled else {
                exceeded = true
                stop.pointee = true
                return
            }
            let end = NSMaxRange(match.range)
            result.append(string.substring(with: NSRange(location: offset, length: end - offset)))
            let value = string.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            let name = string.substring(with: match.range(at: 1))
            let closing = "</" + name + ">"
            if !value.isEmpty && string.range(of: closing, options: [.caseInsensitive, .anchored],
                                               range: NSRange(location: end, length: string.length - end)).location == NSNotFound {
                result.append(closing)
            }
            offset = end
        }
        try Task.checkCancellation()
        guard !exceeded else { throw StatementLimits.tableError }
        result.append(string.substring(from: offset))
        return result as String
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        elementCount += 1
        guard elementCount <= elementLimit, ancestors.count < 64, name.utf8.count <= 128 else {
            tooLarge = true; parser.abortParsing(); return
        }
        if elementCount.isMultiple(of: 256), Task.isCancelled { parser.abortParsing(); return }
        let node = OFXNode(name.uppercased())
        ancestors.last?.children.append(node)
        ancestors.append(node)
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard let node = ancestors.last else { return }
        if !node.children.isEmpty, string.allSatisfy(\.isWhitespace) { return }
        guard string.utf8.count <= StatementLimits.fieldBytes - node.text.utf8.count else {
            tooLarge = true; parser.abortParsing(); return
        }
        node.text.append(string)
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        if ancestors.count > 1 { ancestors.removeLast() }
    }
    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { invalid = true }
}
