import CryptoKit
import FinanceCore
import Foundation
import Testing
@testable import FinanceIntegrations

@Suite(.serialized)
struct StructuredStatementTests {
    private let headings = ["Harbor Card", "Credit card statement", "Statement closing date: November 30, 2026", "New balance: $191.60"]
    private let postings = [
        ["Date","Description","Amount"],
        ["11/03","Whole Foods Market","-72.45"],
        ["11/08","Spotify","-12.99"],
        ["11/12","Juniper Cafe","-21.88"],
        ["11/23","Autopay Payment","+100.00"]
    ]

    private func source() throws -> Data {
        let filename = try #require(Bundle.module.url(forResource: "november", withExtension: "pdf", subdirectory: "Fixtures"))
        return try Data(contentsOf: filename)
    }

    private func sidecar(_ pdf: Data, grid: [[String]], metadata: [String]? = nil, number: Int = 1,
                         count: Int = 1, status: String = "success", sha: String? = nil) throws -> Data {
        let digest = SHA256.hash(data: pdf).map { String(format: "%02x", $0) }.joined()
        let texts: [[String: Any]] = (metadata ?? headings).map { ["type": "text", "text": $0] }
        let blocks = texts + [["type":"table","rows":grid]]
        return try JSONSerialization.data(withJSONObject: ["schemaVersion":1,"status":status,"pageCount":count,"sourceSHA256":sha ?? digest,"pages":[["number":number,"blocks":blocks]]])
    }

    @Test func doclingAndNativeProduceMatchingSnapshotAndPostingIDs() async throws {
        let pdf = try source()
        let extracted = try await CardStatementImporter.preview(doclingJSON: sidecar(pdf, grid: postings), sourcePDF: pdf)
        let native = try await CardStatementImporter.preview(data: pdf, filename: "original.pdf")
        #expect(extracted.issues == [])
        #expect(extracted.extractionSource == .docling)
        #expect(extracted.usedDocling)
        #expect(!extracted.usedOCR)
        #expect(extracted.rows.map(\.id) == (2...5).map { "Page 1, table 1 row \($0)" })
        let end = try #require(extracted.detectedStatementEnd)
        let balance = try #require(extracted.detectedBalance)
        let account = CardStatementImporter.account(name: "Harbor", institution: "Fictional", kind: .credit, currency: "USD", closingBalance: balance, asOf: end)
        #expect(try extracted.snapshot(account: account, closingBalance: balance, balanceDate: end) == native.snapshot(account: account, closingBalance: balance, balanceDate: end))
    }

    @Test func rejectsWrongPDFPartialConversionAndIncompletePageCoverage() async throws {
        let pdf = try source()
        for data in [try sidecar(pdf, grid: postings, sha: String(repeating: "0", count: 64)),
                     try sidecar(pdf, grid: postings, status: "partial_success"),
                     try sidecar(pdf, grid: postings, number: 2), try sidecar(pdf, grid: postings, count: 2),
                     try sidecar(pdf, grid: [["Date","Description","Amount"], ["11/01","Missing"]])] {
            await #expect(throws: ProviderError.self) { try await CardStatementImporter.preview(doclingJSON: data, sourcePDF: pdf) }
        }
    }

    @Test func independentSelectableTextDetectsMissingPostingsAndChangedMetadata() async throws {
        let pdf = try source()
        let missing = try await CardStatementImporter.preview(doclingJSON: sidecar(pdf, grid: Array(postings.dropLast())), sourcePDF: pdf)
        #expect(!missing.canImport)
        #expect(missing.issues.contains(where: { $0.contains("omit or change") }))
        let changed = try await CardStatementImporter.preview(doclingJSON: sidecar(pdf, grid: postings, metadata: Array(headings.dropLast()) + ["New balance: 1.00"]), sourcePDF: pdf)
        #expect(!changed.canImport)
        #expect(changed.issues.contains(where: { $0.contains("closing date or balance") }))
    }

    private func review(_ blocks: [StructuredStatementBlock], kind: AccountKind? = nil) throws -> CardStatementPreview {
        try CardStatementImporter.structuredPreview(pages: [.init(number: 1, blocks: blocks)], expectedPageCount: 1,
            source: .visionDocument, convention: .signedLedger, statementEnd: nil, accountKind: kind)
    }

    @Test func printedPeriodSeparateColumnsRunningBalancesAndCurrencySurviveTableOrder() throws {
        let meta: [StructuredStatementBlock] = [.text("Checking statement\nAccount ending in 4422\n12/15 - 01/14/2022"), .table([["Opening balance","100.00"],["Closing balance","110.00"],["Currency","USD"]])]
        let grid = [["Description","Deposits","Withdrawals","Balance","Posted Date","Currency"], ["Cafe","","30.00","70.00","12/31","USD"], ["Payroll","40.00","","110.00","01/01","USD"]]
        let p = try review(meta + [.table(grid)])
        #expect(p.issues == [])
        #expect(p.reconcilesPrintedBalances)
        #expect(p.extractionSource == .visionDocument)
        #expect(p.detectedCurrency == "USD")
        #expect(p.rows.first?.date == ImportValue.day("2021-12-31"))
        #expect(p.rows.map(\.amount) == [-30,40])
        #expect(p.detectedAccountSuffix == "4422")
        #expect(!p.usedDocling)
        var mixed = grid
        mixed[2][5] = "CAD"
        #expect(try !review(meta + [.table(mixed)]).canImport)
        var broken = grid
        broken[2][3] = "999.00"
        #expect(try !review(meta + [.table(broken)]).canImport)
    }

    @Test func unknownTableOutOfTablePostingAndUnresolvedDateBlockImport() throws {
        let main = StructuredStatementBlock.table([["Date","Description","Amount"],["2022-01-02","Cafe","-5.00"]])
        for block in [StructuredStatementBlock.table([["Unknown","Value"],["Coffee","+4.00"]]),
                      .text("01/03 Payroll +5.00"),
                      .table([["Date","Description","Amount","Other"],["2022-01-03","Store","-1.00","2.00"]]),
                      .table([["Date","Description","Amount"],["","Store","2.00"]]),
                      .table([["Date","Description","Amount"],["01/03","Store","-1.00"]])] {
            let p = try review([main, block])
            #expect(!p.canImport)
        }
    }
    @Test func merchantAndMemoCannotBecomeStatementMetadata() throws {
        let grid = [["Merchant", "Date", "Amount"],
                    ["Transfer from Cedar checking account statement", "2021-01-04", "100.00"],
                    ["Credit card statement copy", "2021-01-08", "-5.00"],
                    ["Account ending in 1234", "2021-01-10", "-12.00"]]
        // No opening or closing balance is available to reveal a silently dropped row.
        let p = try review([.text("Savings statement"), .table(grid)])
        #expect(p.issues == [])
        #expect(p.detectedAccountKind == .savings)
        #expect(p.detectedAccountSuffix == nil)
        #expect(p.rows.map(\.amount) == [100,-5,-12])
        var invalid = grid
        invalid[1][1] = ""
        #expect(try !review([.text("Savings statement"), .table(invalid)]).canImport)
        let balanceInTransactions = [["Date","Merchant","Amount"],["2021-01-01","Opening balance","200.00"],["2021-01-02","Cafe","-15.00"]]
        let ambiguous = try review([.table(balanceInTransactions)])
        #expect(!ambiguous.canImport)
        #expect(ambiguous.rows.map(\.amount) == [-15])
    }

}
