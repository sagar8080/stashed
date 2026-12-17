import CoreGraphics
import CoreText
import FinanceCore
import Foundation
import Testing
@testable import FinanceIntegrations

private typealias PrintedLine = [(CGFloat, String)]
private func printed(_ lines: [PrintedLine]) throws -> Data {
    let bytes = NSMutableData()
    let consumer = try #require(CGDataConsumer(data: bytes))
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
    let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
    pdf.beginPDFPage(nil)
    for (i, fragments) in lines.enumerated() {
        for (x, label) in fragments {
            pdf.textPosition = CGPoint(x: x, y: CGFloat(725 - 24 * i))
            let text = NSAttributedString(string: label, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            CTLineDraw(CTLineCreateWithAttributedString(text), pdf)
        }
    }
    pdf.endPDFPage()
    pdf.closePDF()
    return bytes as Data
}

private func headings(_ titles: String...) -> [PrintedLine] { titles.map { [(40,$0)] } }

// Render fictional PDF fixtures sequentially, mirroring the single-file review queue.
@Suite(.serialized)
struct HistoricalPDFTests {
    @Test func historicalCheckingBalancesAndSparseDebitCreditColumnsSurviveFiveYearsAndRenamedRepeats() async throws {
        let account = CardStatementImporter.account(name: "Checking", institution: "Fictional", kind: .checking, currency: "USD", closingBalance: 0, asOf: .now)
        var distinctIDs = Set<String>()
        for year in 2021...2025 {
            let table: [PrintedLine] = [
                [(40,"Date"),(110,"Description"),(320,"Deposits"),(412,"Withdrawals"),(532,"Balance")],
                [(40,"Dec 28"),(110,"Pine Grocer"),(412,"25.00"),(532,"75.00")],
                [(40,"Dec 28"),(110,"Pine Grocer"),(412,"25.00"),(532,"50.00")],
                [(40,"Jan 2"),(110,"Payroll"),(320,"250.00"),(532,"300.00")]
            ]
            let pdf = try printed(headings("North Checking Account Statement", "Account ending in 1234", "December 15 – January 14, \(year)", "Opening balance 100.00", "Ending balance 300.00") + table)
            let p = try await CardStatementImporter.preview(data: pdf, filename: "2026-unrelated.pdf")
            #expect(p.issues == [])
            #expect(p.reconcilesPrintedBalances)
            #expect(p.detectedAccountKind == .checking)
            #expect(p.detectedAccountSuffix == "1234")
            #expect(p.detectedBalance == 300)
            #expect(p.rows.map(\.amount) == [-25,-25,250])
            #expect(p.rows.first?.date == ImportValue.day("\(year-1)-12-28"))
            let close = try #require(p.detectedStatementEnd)
            #expect(close == ImportValue.day("\(year)-01-14"))
            let a = try p.snapshot(account: account, closingBalance: 300, balanceDate: close)
            let renamed = try await CardStatementImporter.preview(data: pdf, filename: "copy.pdf", statementEnd: .now)
            let b = try renamed.snapshot(account: account, closingBalance: 300, balanceDate: Calendar.current.startOfDay(for: close))
            #expect(a == b)
            distinctIDs.formUnion(a.transactions.map(\.id))
        }
        #expect(distinctIDs.count == 15)
    }

    @Test func unknownHistoricalYearsRequireExplicitClosingDateAcrossFormats() async throws {
        let pdf = try printed(headings("Credit card statement", "New balance 12.00", "Payment due date: February 20, 2026", "Date Description Amount", "12/31 South Cafe -12.00"))
        let csv = Data("Date,Merchant,Amount\nDec 31,South Cafe,-12.00".utf8)
        for (name, file) in [("2025-01.pdf", pdf), ("2025-01.csv", csv)] {
            let unresolved = try await CardStatementImporter.preview(data: file, filename: name)
            #expect(unresolved.requiresStatementEnd)
            #expect(!unresolved.canImport)
            #expect(unresolved.rows.isEmpty)
            let p = try await CardStatementImporter.preview(data: file, filename: name, statementEnd: ImportValue.day("2021-01-15"))
            #expect(p.canImport)
            #expect(p.rows.first?.date == ImportValue.day("2020-12-31"))
            #expect(!p.reconcilesPrintedBalances)
        }
    }

    @Test func statementsRejectMixedAccountsPeriodsOrInconsistentBalances() async throws {
        let header = headings("Savings account statement", "Statement period: 02/01/2024 through 02/29/2024", "Account number: XXXX1234", "Opening balance: 60.00", "Ending balance: 50.00")
        let headingsAndRow = headings("Date Description Amount", "02/29 Cafe -10.00")
        for extra in ["Account ending in 5678", "Closing date: 03/31/2024", "Ending balance: 49.99", "03/02 Store -4.00", "01/20 Store -4.00"] {
            let p = try await CardStatementImporter.preview(data: printed(header + headingsAndRow + headings(extra)), filename: "mixed.pdf")
            #expect(!p.canImport)
            #expect(!p.reconcilesPrintedBalances)
        }
        let wrong = try await CardStatementImporter.preview(data: printed(header + headingsAndRow), filename: "account.pdf", accountKind: .credit)
        #expect(!wrong.canImport)
    }

    @Test func bankSavingsAndCardLiabilityBalancesUseTheirOwnSigns() async throws {
        let card = try printed(headings("Credit card statement", "Statement period: February 1 – 29, 2024", "Previous balance $20.00", "New balance $10.00 CR", "Payments", "02/29 Payment received 30.00"))
        let p = try await CardStatementImporter.preview(data: card, filename: "card.pdf")
        #expect(p.issues == [])
        #expect(p.detectedBalance == 10)
        #expect(p.reconcilesPrintedBalances)
        let bank = try printed(headings("Savings statement", "Beginning balance on February 1, 2024: $20.00", "Ending balance on February 29, 2024: ($10.00)", "Withdrawals and other debits", "Feb 29 Local shop 30.00"))
        let b = try await CardStatementImporter.preview(data: bank, filename: "savings.pdf")
        #expect(b.issues == [])
        #expect(b.detectedBalance == -10)
        #expect(b.detectedStatementEnd == ImportValue.day("2024-02-29"))
        #expect(b.rows.first?.amount == -30)
        #expect(b.reconcilesPrintedBalances)
    }

    @Test func noActivityNeedsIndependentOpeningClosingAndDate() async throws {
        let header = headings("Checking statement", "Statement closing date: November 30, 2021", "Opening balance 100.00", "No transactions this statement period")
        let zero = try await CardStatementImporter.preview(data: printed(header + headings("Closing balance 100.00")), filename: "no-activity.pdf")
        #expect(zero.canImport)
        #expect(zero.reconcilesPrintedBalances)
        #expect(zero.rows.isEmpty)
        let close = try #require(zero.detectedStatementEnd)
        let account = CardStatementImporter.account(name: "Checking", institution: "Test", kind: .checking, currency: "USD", closingBalance: 100, asOf: close)
        let snapshot = try zero.snapshot(account: account, closingBalance: 100, balanceDate: close)
        #expect(snapshot.transactions.isEmpty)
        #expect(snapshot.balances.map(\.amount) == [100])
        for extra in ["Closing balance 101.00", "Amount due 100.00", "Closing balance 100.00\n11/04 Market -22.00"] {
            let check = try await CardStatementImporter.preview(data: printed(header + headings(extra)), filename: "incomplete.pdf")
            #expect(!check.canImport)
        }
    }

    @Test func bankRunningBalancesDisambiguateOnlyUnsignedAmountsInChronologicalOrReverseOrder() async throws {
        let header = headings("Checking account statement", "Statement dates: Jan 1 – 31, 2022", "Opening balance 100.00", "Ending balance 110.00")
            + [[(40,"Date"),(120,"Description"),(390,"Amount"),(520,"Balance")]]
        let buy: PrintedLine = [(40,"01/10"),(120,"Market"),(390,"20.00"),(520,"80.00")]
        let earn: PrintedLine = [(40,"01/12"),(120,"Payroll"),(390,"30.00"),(520,"110.00")]
        for rows in [[buy, earn], [earn, buy]] {
            let p = try await CardStatementImporter.preview(data: printed(header + rows), filename: "activity.pdf")
            #expect(p.issues == [])
            #expect(p.rows.first { $0.merchant == "Market" }?.amount == -20)
            #expect(p.rows.first { $0.merchant == "Payroll" }?.amount == 30)
            #expect(p.reconcilesPrintedBalances)
        }
        let wrong: PrintedLine = [(40,"01/10"),(120,"Market"),(390,"+20.00"),(520,"80.00")]
        let p = try await CardStatementImporter.preview(data: printed(header + [wrong, earn]), filename: "contradictory.pdf")
        #expect(!p.canImport)
        #expect(p.issues.contains(where: { $0.contains("running balances") }))
    }

    @Test func printedPostingDateControlsTheStatementBoundaryAndTrailingMinusIsRecognized() async throws {
        let data = try printed(headings("Credit card statement", "Period ending February 29, 2024", "Previous balance 25.00", "New balance 35.00") + [
            [(40,"Trans Date"),(135,"Posting Date"),(235,"Description"),(475,"Amount")],
            [(40,"01/31"),(135,"02/02"),(235,"Bookshop"),(475,"$10.00-")]
        ])
        let preview = try await CardStatementImporter.preview(data: data, filename: "activity.pdf")
        #expect(preview.issues == [])
        #expect(preview.rows.first?.amount == -10)
        #expect(preview.rows.first?.date == ImportValue.day("2024-02-02"))
        #expect(preview.reconcilesPrintedBalances)
    }

    @Test func datedBalanceTableRowsDoNotBecomeCashFlow() async throws {
        let pdf = try printed(headings("Everyday checking", "Currency: USD", "Date Description Amount", "04/01/2021 Beginning balance 90.00", "04/02 North Books -15.00", "04/30/2021 Ending balance 75.00"))
        let p = try await CardStatementImporter.preview(data: pdf, filename: "table.pdf")
        #expect(p.issues == [])
        #expect(p.rows.map(\.amount) == [-15])
        #expect(p.rows.first?.date == ImportValue.day("2021-04-02"))
        #expect(p.detectedStatementEnd == ImportValue.day("2021-04-30"))
        #expect(p.reconcilesPrintedBalances)
    }
    @Test func structuredExtractionMustPreserveAnIndependentOpeningWithoutAClosing() throws {
        let pdf = try printed(headings("Checking statement", "Opening balance 100.00", "Statement date: January 31, 2021",
                                       "Date Description Amount", "01/05 Cedar Payroll +20.00"))
        let page = StructuredStatementPage(number: 1, blocks: [
            .text("Checking statement\nOpening balance 105.00\nStatement date: January 31, 2021"),
            .table([["Date","Description","Amount"], ["01/05","Cedar Payroll","+20.00"]])])
        let result = try CardStatementImporter.structuredPreview(pages: [page], expectedPageCount: 1, source: .docling,
            convention: .signedLedger, statementEnd: nil, accountKind: .checking, sourcePDF: pdf)
        #expect(!result.canImport)
        #expect(result.issues.contains(where: { $0.contains("selectable text") }))
    }

    @Test func germanTextPDFReadsDayFirstDatesCommaDecimalsAndReconciles() async throws {
        let pdf = try printed(headings("Kontoauszug", "Zeitraum: 01.01.2026 bis 31.01.2026", "Alter Kontostand 1.000,00", "Neuer Kontostand 3.260,54") + [
            [(40,"Datum"),(120,"Beschreibung"),(470,"Betrag")],
            [(40,"02.01.2026"),(120,"Stadtwerke"),(470,"-234,56")],
            [(40,"15.01."),(120,"Gehalt"),(470,"2.500,00")],
            [(40,"31.01.2026"),(120,"Kontoführung"),(470,"-4,90")]
        ])
        let p = try await CardStatementImporter.preview(data: pdf, filename: "auszug.pdf", accountKind: .checking)
        #expect(p.issues == [])
        #expect(p.reconcilesPrintedBalances)
        #expect(p.detectedStatementEnd == ImportValue.day("2026-01-31"))
        #expect(p.rows.map(\.amount) == [Decimal(string: "-234.56")!, 2500, Decimal(string: "-4.9")!])
        #expect(p.rows.map(\.date) == ["2026-01-02", "2026-01-15", "2026-01-31"].map { ImportValue.day($0)! })
        // A digit group printed as its own word could belong to the description or the amount.
        let split = try printed(headings("Période du 01/01/2026 au 31/01/2026", "Date Libellé Montant", "05/01/2026 Loyer 1 234,56", "20/01/2026 Boulangerie -12,50"))
        let french = try await CardStatementImporter.preview(data: split, filename: "releve.pdf")
        #expect(!french.canImport)
        #expect(french.rows.map(\.amount) == [Decimal(string: "-12.5")!])
    }
}

extension HistoricalPDFTests {
    @Test func continuedCardSectionsSetDirectionAndSummaryAmountsStayOutOfActivity() async throws {
        let header = headings("Credit card billing statement", "Account ending in XXXX 1234",
                              "Billing cycle closing date: February 29, 2024", "Previous balance 50.00",
                              "New balance 58.00", "Date Description Amount")
        let activity = headings("Purchases & Adjustments (continued)", "02/15 Store 10.00",
                                "Payments & Credits - continued", "02/16 Store refund 5.00",
                                "Available credit $150.00", "New charges", "02/17 Cafe 2.00",
                                "Fees", "02/18 Monthly fee 1.00", "Minimum payment due $12.00")
        let totals = headings("2024 Totals Year-to-Date", "Fees assessed this year $15.00")
        let data = try printed(header + activity + totals)
        for sign in CardAmountConvention.allCases {
            let result = try await CardStatementImporter.preview(data: data, filename: "card.pdf", convention: sign)
            #expect(result.issues.isEmpty)
            #expect(result.detectedAccountSuffix == "1234")
            #expect(result.detectedAccountKind == .credit)
            #expect(result.rows.map(\.amount) == [-10, 5, -2, -1])
            #expect(result.reconcilesPrintedBalances)
        }
        for extra in ["02/19 Minimum payment due", "Merchant without date $3.00", "Card ending 9999"] {
            let invalid = try printed(header + activity + headings(extra))
            let result = try await CardStatementImporter.preview(data: invalid, filename: "partial.pdf")
            #expect(!result.canImport)
        }
    }

    @Test func suffixRequiresExplicitLabelOrMaskAndExactlyFourVisibleDigits() {
        for text in ["Account ending 1234", "Card ending with 1234", "Card ending in **** 1234", "Account number: XXXX1234"] {
            #expect(CardPDF.Format.accountSuffix(text) == "1234")
        }
        for text in ["Account 1234", "Account ending in XXXX12345", "Card ending 1234 1234", "Reference ending 1234"] {
            #expect(CardPDF.Format.accountSuffix(text) == nil)
        }
    }

    @Test func aSaleOutsideTheBillingCycleDoesNotInvalidateThePostedDate() throws {
        // Emulate a text reader that recognizes the entire heading as one fragment,
        // so the amount column geometry is unavailable.
        let lines = ["Credit card account statement", "Statement period: 2024-02-01 to 2024-02-29",
                     "Previous balance 25.00", "New balance 35.00", "Date of Transaction Date Posted Description Amount",
                     "Purchases (continued)", "01/12 02/01 Bookshop 10.00"].map { text in
            CardPDF.Line(text: text, confidence: 1, midY: 0, fragments: [.init(text: text, rect: .zero, confidence: 1)])
        }
        let result = try ImportValue.$region.withValue(Locale(identifier: "en_GB")) {
            try CardPDF.review(pages: [.init(number: 1, lines: lines)], initial: CardStatementPreview(),
                               convention: .signedLedger, end: nil, accountKind: nil)
        }
        #expect(result.notices.isEmpty)
        #expect(result.rows.first?.date == ImportValue.day("2024-02-01"))
        #expect(result.reconcilesPrintedBalances)
    }

    @Test func cardBalanceEvidenceOutranksPurchaseCounts() async throws {
        let header = headings("Credit card statement", "Statement period: February 1 – 29, 2024",
                              "Previous balance $50.00", "New balance $20.00", "Date Description Amount")
        let refunds = try printed(header + headings("02/15 Market refund 10.00", "02/16 Store refund 20.00"))
        let exact = try await CardStatementImporter.preview(data: refunds, filename: "credits.pdf")
        #expect(exact.reconcilesPrintedBalances)
        #expect(exact.suggestedConvention(for: .credit, reading: .signedLedger) == nil)
        let marked = try printed(header + headings("02/15 Market 10.00 CR", "02/16 Store 20.00 CR"))
        for sign in CardAmountConvention.allCases {
            let fixed = try await CardStatementImporter.preview(data: marked, filename: "marked.pdf", convention: sign)
            #expect(fixed.reconcilesPrintedBalances)
            #expect(fixed.suggestedConvention(for: .credit, reading: sign) == nil)
        }
    }

    @Test func singlePurchaseAndMixedSectionsSuggestOnlyAnExactCardReading() async throws {
        let header = headings("Credit card statement", "Statement period: February 1 – 29, 2024",
                              "Previous balance $20.00", "New balance $32.00", "Date Description Amount")
        for lines in [headings("02/15 Cafe 12.00"), headings("02/15 Cafe 22.00", "Payments", "02/16 Card settlement 10.00")] {
            let data = try printed(header + lines)
            let initial = try await CardStatementImporter.preview(data: data, filename: "card.pdf")
            #expect(!initial.canImport)
            let sign = try #require(initial.suggestedConvention(for: .credit, reading: .signedLedger))
            #expect(sign == .chargesPositive)
            let other = try await CardStatementImporter.preview(data: data, filename: "card.pdf", convention: sign)
            #expect(other.reconcilesPrintedBalances)
            #expect(other.payments - other.charges == -12)
            #expect(other.suggestedConvention(for: .credit, reading: sign) == nil)
        }
    }

    @Test func unexplainedCentBlocksBothReadings() async throws {
        let card = try printed(headings("Credit card statement", "Statement period: February 1 – 29, 2024",
                                        "Previous balance $20.00", "New balance $32.01", "Date Description Amount",
                                        "02/15 Cafe 10.00", "02/16 Bus 2.00"))
        for sign in CardAmountConvention.allCases {
            let p = try await CardStatementImporter.preview(data: card, filename: "gap.pdf", convention: sign)
            #expect(!p.canImport)
            #expect(!p.reconcilesPrintedBalances)
            let calculated = try #require(p.calculatedClosingBalance)
            let printed = try #require(p.detectedBalance)
            #expect(calculated == (sign == .chargesPositive ? -32 : -8))
            #expect(calculated - printed == (sign == .chargesPositive ? Decimal(1) : Decimal(2401)) / 100)
            #expect(p.suggestedConvention(for: .credit, reading: sign) == nil)
        }
    }

    @Test func automaticCardImportRequiresAnExactReread() async throws {
        func statement(_ closing: String) throws -> Data {
            try printed(headings("Example Bank", "Credit card statement", "Account ending in 1234", "Currency USD",
                                 "Statement period: February 1 – 29, 2024", "Previous balance $20.00", "New balance " + closing,
                                 "Date Description Amount", "02/15 Cafe 12.00"))
        }
        let evidence = try await AutomaticStatement.read(data: statement("32.00"), filename: "card.pdf")
        #expect(evidence.snapshot.transactions.map(\.amount) == [-12])
        #expect(evidence.snapshot.accounts.first?.balance == -32)
        await #expect(throws: AutomaticStatement.Issue.verification) {
            try await AutomaticStatement.read(data: statement("32.01"), filename: "gap.pdf")
        }
    }

    @Test func unsignedBankSubtractionsDoNotInheritTheDepositSection() async throws {
        let bank = try printed(headings("Checking account statement", "Statement period: February 1 – 29, 2024",
                                        "Opening balance 100.00", "Ending balance 103.00", "Deposits and other additions",
                                        "02/15 Interest 20.00", "ATM and debit card subtractions", "02/16 Market 10.00",
                                        "Other subtractions", "02/17 Gym 5.00", "Service fees", "02/18 Monthly fee 2.00"))
        let p = try await CardStatementImporter.preview(data: bank, filename: "checking.pdf")
        #expect(p.reconcilesPrintedBalances)
        #expect(p.rows.map(\.amount) == [20, -10, -5, -2])
    }
}

extension HistoricalPDFTests {
    @Test func tableReaderUsesTheSameBillingWindowAsTheTextReader() throws {
        let page = StructuredStatementPage(number: 1, blocks: [
            .text("Credit card statement\nStatement period: 2024-02-01 to 2024-02-29\nPrevious balance 25.00\nNew balance 35.00"),
            .table([["Transaction Date", "Post Date", "Description", "Amount"], ["01/12", "02/01", "Bookshop", "10.00"]])
        ])
        let result = try ImportValue.$region.withValue(Locale(identifier: "en_GB")) {
            try CardStatementImporter.structuredPreview(pages: [page], expectedPageCount: 1, source: .visionDocument,
                convention: .chargesPositive, statementEnd: nil, accountKind: nil)
        }
        #expect(result.notices.isEmpty)
        #expect(result.rows.first?.date == ImportValue.day("2024-02-01"))
        #expect(result.reconcilesPrintedBalances)
    }

    @Test func stackedPostingColumnsCarryAcrossSectionsAndNewYear() async throws {
        let header = headings("www.bankofamerica.com", "Previous Balance $30.00", "New Balance Total $24.00",
                              "Total Credit Line $500.00", "Statement Closing Date 01/12/2024",
                              "Payments must be in U.S. dollars", "Example ! Account # XXXX XXXX XXXX 4321 ! December 13 - January 12, 2024",
                              "Transactions", "Transaction Posting Reference Account",
                              "Date Date Description Number Number Amount Total")
        let activity = headings("Payments and Other Credits", "01/02 01/04 PAYMENT FROM CHK 1001 4321 -25.00",
                                "TOTAL PAYMENTS AND OTHER CREDITS FOR THIS PERIOD -$25.00",
                                "Purchases and Adjustments", "12/11 12/13 Market 00AB 4321 8.00",
                                "12/12 12/14 Cafe 1050 4321 3.00", "12/31 01/02 Books 1234 4321 6.00",
                                "Interest Charged", "01/12 01/12 INTEREST CHARGED ON PURCHASES 2.00",
                                "01/12 01/12 INTEREST CHARGED ON DIR DEP 0.00")
        let data = try printed(header + activity)
        let preview = try await CardStatementImporter.preview(data: data, filename: "stacked.pdf", convention: .chargesPositive)
        #expect(preview.issues == [])
        #expect(preview.reconcilesPrintedBalances)
        #expect(preview.detectedInstitution == "Bank of America")
        #expect(preview.detectedAccountKind == .credit)
        #expect(preview.detectedCurrency == "USD")
        #expect(preview.detectedAccountSuffix == "4321")
        #expect(preview.detectedStatementStart == ImportValue.day("2023-12-13"))
        #expect(preview.rows.map(\.amount) == [25, -8, -3, -6, -2])
        #expect(preview.rows.map(\.merchant) == ["PAYMENT FROM CHK", "Market", "Cafe", "Books", "INTEREST CHARGED ON PURCHASES"])
        #expect(preview.rows.map { ImportValue.dayString($0.date) } == ["2024-01-04","2023-12-13","2023-12-14","2024-01-02","2024-01-12"])
        #expect(preview.rows.last?.category == "Interest Charges")
        let evidence = try await AutomaticStatement.read(data: data, filename: "stacked.pdf")
        #expect(evidence.snapshot.accounts.first?.balance == -24)
        #expect(evidence.snapshot.transactions.count == 5)
        let outside = try printed(header + headings("Purchases", "12/10 12/12 Store 1200 4321 1.00"))
        let rejected = try await CardStatementImporter.preview(data: outside, filename: "outside.pdf")
        #expect(rejected.issues.contains { $0.contains("outside") })
    }
}
