import FinanceCore
import Foundation
import Testing
@testable import FinanceIntegrations

private func day(_ value: String) -> Date { ImportValue.day(value)! }
private func amounts(_ values: String...) -> [Decimal] { values.map { Decimal(string: $0)! } }

private func preview(_ text: String, region: String? = nil, end: Date? = nil) async throws -> CardStatementPreview {
    let data = Data(text.utf8)
    guard let region else { return try await CardStatementImporter.preview(data: data, filename: "export.csv", statementEnd: end) }
    return try await ImportValue.$region.withValue(Locale(identifier: region)) {
        try await CardStatementImporter.preview(data: data, filename: "export.csv", statementEnd: end)
    }
}

@Test func germanCSVWithPreambleSemicolonsAndThousandsDots() async throws {
    let p = try await preview("""
    "Kontonummer:";"DE00 1234 5678 9012 3456 78";
    "Von:";"01.01.2026";
    "Kontostand vom 31.01.2026:";"1.234,56 EUR";

    "Buchungstag";"Wertstellung";"Buchungstext";"Auftraggeber / Begünstigter";"Verwendungszweck";"Betrag (EUR)";
    "02.01.2026";"02.01.2026";"Lastschrift";"Stadtwerke";"Abschlag Januar";"-1.234,56";
    "15.01.2026";"15.01.2026";"Gutschrift";"Arbeitgeber GmbH";"Gehalt";"2.500,00";
    "31.01.2026";"01.02.2026";"Abschluss";"";"Kontoführung";"-4,90";
    """, region: "en_US")
    #expect(p.issues == [])
    #expect(p.rows.map(\.amount) == amounts("-1234.56", "2500", "-4.9"))
    #expect(p.rows.map(\.date) == [day("2026-01-02"), day("2026-01-15"), day("2026-01-31")])
    // A blank payee falls back to the purpose of payment.
    #expect(p.rows.map(\.merchant) == ["Stadtwerke", "Arbeitgeber GmbH", "Kontoführung"])
}

@Test func frenchCSVWithExcelSeparatorLineNoBreakSpacesAndDebitCreditColumns() async throws {
    let p = try await preview("""
    sep=;
    Date;Libellé;Débit;Crédit;Solde
    31/01/2026;Loyer janvier;1\u{202F}234,56;;2\u{00A0}000,00
    05/01/2026;Virement salaire;;2\u{00A0}500,00;3\u{202F}234,56
    03/01/2026;Boulangerie;12,50 €;;734,56
    """, region: "en_US")
    #expect(p.issues == [])
    #expect(p.rows.map(\.amount) == amounts("-1234.56", "2500", "-12.5"))
    #expect(p.rows.map(\.date) == [day("2026-01-31"), day("2026-01-05"), day("2026-01-03")])
}

@Test func ukDayFirstCSVWithPoundSignsInBothImporters() async throws {
    let text = """
    Date,Description,Amount
    03/01/2026,Tesco Stores,-£45.20
    14/01/2026,Salary,"£2,150.00"
    28/01/2026,Pret A Manger,£-6.95
    """
    let p = try await preview(text, region: "en_US")
    #expect(p.issues == [])
    #expect(p.rows.map(\.amount) == amounts("-45.2", "2150", "-6.95"))
    #expect(p.rows.map(\.date) == [day("2026-01-03"), day("2026-01-14"), day("2026-01-28")])
    let provider = try ImportValue.$region.withValue(Locale(identifier: "en_US")) {
        try CSVImportProvider(data: Data(text.utf8), accountName: "Current", closingBalance: 100, currency: "GBP")
    }
    #expect(provider.notices == [])
    #expect(provider.snapshot.transactions.map(\.date) == p.rows.map(\.date))
}

@Test func ambiguousDatesUseTheRegionAsTiebreakAndAreFlagged() async throws {
    let text = """
    Date,Description,Amount
    01/02/2026,Cafe,-3.50
    03/02/2026,Bakery,-4.00
    05/02/2026,Market,-20.00
    """
    let british = try await preview(text, region: "en_GB")
    #expect(british.rows.map(\.date) == [day("2026-02-01"), day("2026-02-03"), day("2026-02-05")])
    #expect(british.issues == [])
    #expect(british.notices.count == 1)
    #expect(british.notices.first?.contains("day/month") == true)
    // The assumption is shown in the review, but it doesn't block the import.
    #expect(british.canImport)
    let american = try await preview(text, region: "en_US")
    #expect(american.rows.map(\.date) == [day("2026-01-02"), day("2026-03-02"), day("2026-05-02")])
    #expect(american.notices.first?.contains("month/day") == true)
    #expect(american.canImport)
    // A closing date of 28 February rules out postings in March and May.
    let closed = try await preview(text, region: "en_US", end: day("2026-02-28"))
    #expect(closed.issues == [] && closed.notices == [])
    #expect(closed.rows.map(\.date) == british.rows.map(\.date))
    // The simple importer still imports, and reports the assumption.
    let provider = try ImportValue.$region.withValue(Locale(identifier: "de_DE")) {
        try CSVImportProvider(data: Data(text.utf8), accountName: "Card", closingBalance: 0)
    }
    #expect(provider.snapshot.transactions.first?.date == day("2026-02-01"))
    #expect(provider.notices.count == 1)
}

@Test func datesInOneFileNeverMixOrders() async throws {
    let p = try await preview("Date,Description,Amount\n13/01/2026,Cafe,-3.50\n01/14/2026,Bakery,-4.00\n01/15/2026,Shop,-1.00", region: "en_US")
    #expect(!p.canImport)
    #expect(p.issues.contains { $0.contains("some dates are day/month and others month/day") })
    // The majority order wins, so the remaining row is reported rather than read the other way.
    #expect(p.rows.map(\.date) == [day("2026-01-14"), day("2026-01-15")])
}

@Test func amountColumnsDecideTheirDecimalMarkFromEveryValue() async throws {
    // 1.234 alone could be 1.234 or 1234. The comma in 3,50 settles it for the column.
    let euro = try await preview("Datum;Beschreibung;Betrag\n2026-01-05;Miete;-1.234\n2026-01-06;Kaffee;-3,50", region: "en_US")
    #expect(euro.issues == [])
    #expect(euro.rows.map(\.amount) == amounts("-1234", "-3.5"))
    let dollar = try await preview("Date,Description,Amount\n2026-01-05,Rent,\"-1,234\"\n2026-01-06,Coffee,-3.50", region: "de_DE")
    #expect(dollar.issues == [])
    #expect(dollar.rows.map(\.amount) == amounts("-1234", "-3.5"))
    // A debit column with no proof borrows the mark the credit column proves.
    let borrowed = try await preview("Datum;Text;Soll;Haben\n2026-01-05;Miete;1.234;\n2026-01-06;Zins;;2,50", region: "en_US")
    #expect(borrowed.issues == [])
    #expect(borrowed.rows.map(\.amount) == amounts("-1234", "2.5"))
    // Without any proof the region decides and the review flags it.
    let unclear = "Datum;Text;Betrag\n2026-01-05;Miete;-1.234\n2026-01-06;Zins;500"
    let german = try await preview(unclear, region: "de_DE")
    #expect(german.rows.first?.amount == -1234)
    #expect(german.issues == [])
    #expect(german.notices.count == 1)
    #expect(german.notices.first?.contains("“-1.234”") == true)
    let american = try await preview(unclear, region: "en_US")
    #expect(american.rows.first?.amount == Decimal(string: "-1.234"))
    #expect(american.canImport && american.notices.count == 1)
    let mixed = try await preview("Date;Text;Amount\n2026-01-05;A;1.234,50\n2026-01-06;B;12.50", region: "en_US")
    #expect(mixed.issues.contains { $0.contains("mixes decimal commas and decimal points") })
    #expect(!mixed.canImport)
}

@Test func printedAmountFormsAndCurrencies() {
    func value(_ text: String, _ mark: Character? = nil) -> Decimal? { CardValues.amount(text, convention: .signedLedger, decimal: mark) }
    let cases: [(String, String)] = [
        ("1.234,56", "1234.56"), ("1\u{202F}234,56", "1234.56"), ("1 234,56", "1234.56"), ("1'234.56", "1234.56"),
        ("1,234.56", "1234.56"), ("-12,50", "-12.5"), ("12,50-", "-12.5"), ("(12,50)", "-12.5"), ("€12,50", "12.5"),
        ("12,50 €", "12.5"), ("-12,50 €", "-12.5"), ("CHF 1'234.50", "1234.5"), ("1'234.50 CHF", "1234.5"),
        ("₹1,23,456.78", "123456.78"), ("kr 1 234,56", "1234.56"), ("1.234,56 kr", "1234.56"), ("USD 12.00", "12"),
        ("12,00 EUR", "12"), ("EUR -5,00", "-5"), ("R$ 1.234,56", "1234.56"), ("£2,150.00", "2150"), ("19,00 CR", "19")]
    for (text, expected) in cases { #expect(value(text) == Decimal(string: expected), "\(text)") }
    #expect(value("1.234") == Decimal(string: "1.234"))
    #expect(value("1.234", ",") == 1234)
    #expect(value("1,234", ",") == Decimal(string: "1.234"))
    for invalid in ["1.234,56.7", "1,23", "12,5,0", "--5", "(5)-", "ABC 5,00", "1.2.3", "€"] { #expect(value(invalid, ".") == nil, "\(invalid)") }
}

@Test func writtenMonthsInSupportedLanguages() async throws {
    let end = day("2026-12-31")
    let cases: [(String, String)] = [
        ("31 Jan 2026", "2026-01-31"), ("Jan 31, 2026", "2026-01-31"), ("31. Januar 2026", "2026-01-31"), ("5. März 2026", "2026-03-05"),
        ("31 janv. 2026", "2026-01-31"), ("15 févr. 2026", "2026-02-15"), ("1er janvier 2026", "2026-01-01"), ("3 de marzo de 2026", "2026-03-03"),
        ("7 maggio 2026", "2026-05-07"), ("12 mei 2026", "2026-05-12"), ("20 de dezembro de 2026", "2026-12-20"), ("31-Jan-26", "2026-01-31"),
        ("2 août 2026", "2026-08-02"), ("9 okt 2026", "2026-10-09"), ("4 set 2026", "2026-09-04"), ("31.01.", "2026-01-31"),
        ("2026/01/31", "2026-01-31"), ("20260131", "2026-01-31")]
    for (text, expected) in cases { #expect(CardValues.date(text, end: end, order: .dayFirst) == day(expected), "\(text)") }
    #expect(CardValues.date("12.50", end: end, order: .dayFirst) == nil)
    let p = try await preview("Datum;Beschreibung;Betrag\n2. Jan. 2026;Bäckerei;-3,20\n15. März 2026;Gehalt;2.000,00", region: "en_US")
    #expect(p.issues == [])
    #expect(p.rows.map(\.date) == [day("2026-01-02"), day("2026-03-15")])
}

@Test func localizedHeadersMapToImporterRoles() async throws {
    let cases: [(String, String)] = [
        ("Buchungstag", "posting date"), ("Valuta", "value date"), ("Auftraggeber/Empfänger", "payee"), ("Betrag (EUR)", "amount"),
        ("Soll", "debit"), ("Haben", "credit"), ("Saldo", "balance"), ("Währung", "currency"), ("Libellé", "description"),
        ("Débit euros", "debit"), ("Crédit", "credit"), ("Solde", "balance"), ("Fecha Operación", "transaction date"),
        ("Concepto", "description"), ("Importe", "amount"), ("Data contabile", "posting date"), ("Importo (EUR)", "amount"),
        ("Naam / Omschrijving", "description"), ("Af Bij", "type"), ("Bedrag (EUR)", "amount"), ("Data Lançamento", "posting date"),
        ("Descrição", "description"), ("Valor (R$)", "amount"), ("Paid out", "debit"), ("Amount (GBP)", "amount")]
    for (header, role) in cases { #expect(CardTable.column(header) == role, "\(header)") }
    // Dutch exports give an unsigned amount and an Af/Bij direction.
    let dutch = try await preview("""
    "Datum","Naam / Omschrijving","Rekening","Af Bij","Bedrag (EUR)","Mutatiesoort"
    "20260105","Albert Heijn","NL00BANK0123456789","Af","12,50","Betaalautomaat"
    "20260125","Werkgever BV","NL00BANK0123456789","Bij","2.100,00","Overschrijving"
    """)
    #expect(dutch.issues == [])
    #expect(dutch.rows.map(\.amount) == amounts("-12.5", "2100"))
    #expect(dutch.rows.first?.date == day("2026-01-05"))
}

@Test func structuredExtractionReadsDayFirstDatesAndDecimalCommas() throws {
    let page = StructuredStatementPage(number: 1, blocks: [
        .text("Girokonto\nKontoauszug vom 01.01.2026 bis 31.01.2026\nAlter Kontostand 1.000,00\nNeuer Kontostand 3.260,54"),
        .table([["Buchungstag", "Wertstellung", "Verwendungszweck", "Soll", "Haben", "Saldo"],
                ["02.01.2026", "02.01.2026", "Stadtwerke", "234,56", "", "765,44"],
                ["15.01.2026", "15.01.2026", "Gehalt", "", "2.500,00", "3.265,44"],
                ["31.01.2026", "31.01.2026", "Kontoführung", "4,90", "", "3.260,54"]])])
    let p = try ImportValue.$region.withValue(Locale(identifier: "en_US")) {
        try CardStatementImporter.structuredPreview(pages: [page], expectedPageCount: 1, source: .visionDocument,
                                                    convention: .signedLedger, statementEnd: nil, accountKind: .checking)
    }
    #expect(p.issues == [])
    #expect(p.reconcilesPrintedBalances)
    #expect(p.detectedStatementEnd == day("2026-01-31"))
    #expect(p.detectedOpeningBalance == 1000)
    #expect(p.detectedBalance == Decimal(string: "3260.54"))
    #expect(p.rows.map(\.amount) == amounts("-234.56", "2500", "-4.9"))
    #expect(p.rows.map(\.date) == [day("2026-01-02"), day("2026-01-15"), day("2026-01-31")])
}
