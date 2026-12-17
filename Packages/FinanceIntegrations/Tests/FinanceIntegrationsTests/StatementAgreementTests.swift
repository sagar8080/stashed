import FinanceCore
import Foundation
import Testing
@testable import FinanceIntegrations

private func row(_ day: String, _ merchant: String, _ amount: String) -> CardStatementRow {
    CardStatementRow(id: UUID().uuidString, date: ImportValue.day(day)!, merchant: merchant, amount: Decimal(string: amount)!,
                     evidence: "", category: "", sourceID: nil)
}

private func reading(_ rows: [CardStatementRow], opening: Decimal? = nil, closing: Decimal? = nil) -> CardStatementPreview {
    var preview = CardStatementPreview()
    preview.rows = rows
    preview.detectedOpeningBalance = opening
    preview.detectedBalance = closing
    return preview
}

@Test func twoReadingsAgreeWhenEveryDayAndAmountMatches() {
    let text = reading([row("2026-11-03", "Whole Foods Market", "-42.10"), row("2026-11-05", "Juniper Cafe", "-7.50"),
                        row("2026-11-05", "Juniper Cafe", "-7.50")], closing: 100)
    let table = reading([row("2026-11-05", "JUNIPER  CAFE", "-7.50"), row("2026-11-03", "Whole Foods Market", "-42.10"),
                         row("2026-11-05", "Juniper Cafe", "-7.50")], closing: 100)
    let result = StatementAgreement.compare(text: text, table: table)
    #expect(result.agrees && result.matched == 3 && result.comparedBalance)
    #expect(result.descriptions.isEmpty)
}

@Test func aMisreadDescriptionIsNotedWithoutBreakingAgreement() {
    let result = StatementAgreement.compare(text: reading([row("2026-11-03", "North Books", "-24.50")]),
                                            table: reading([row("2026-11-03", "Nortn B0oks", "-24.50")]))
    #expect(result.agrees && !result.comparedBalance)
    #expect(result.descriptions.map(\.table) == ["Nortn B0oks"])
}

@Test func differencesNameTheRowAndWhatDiffers() {
    let text = reading([row("2026-11-03", "North Books", "-24.50"), row("2026-11-07", "Harbor Payroll", "3200"),
                        row("2026-11-09", "City Transit", "-35")], opening: 4200, closing: 5176)
    let table = reading([row("2026-11-03", "North Books", "-21.50"), row("2026-11-08", "Harbor Payroll", "3200"),
                         row("2026-11-12", "South Cafe", "-12")], opening: 4200, closing: 5167)
    let result = StatementAgreement.compare(text: text, table: table)
    #expect(result.disagrees && result.matched == 0)
    #expect(result.differences == [
        .amount(text: .init(date: ImportValue.day("2026-11-03")!, merchant: "North Books", amount: Decimal(string: "-24.50")!),
                table: Decimal(string: "-21.50")!),
        .date(text: .init(date: ImportValue.day("2026-11-07")!, merchant: "Harbor Payroll", amount: 3200), table: ImportValue.day("2026-11-08")!),
        .onlyText(.init(date: ImportValue.day("2026-11-09")!, merchant: "City Transit", amount: -35)),
        .onlyTable(.init(date: ImportValue.day("2026-11-12")!, merchant: "South Cafe", amount: -12)),
        .closingBalance(text: 5176, table: 5167)])
}

@Test func aDuplicateOnlyOneReaderFoundIsADifference() {
    let twice = [row("2026-11-05", "Juniper Cafe", "-7.50"), row("2026-11-05", "Juniper Cafe", "-7.50")]
    let result = StatementAgreement.compare(text: reading(twice), table: reading([twice[0]]))
    #expect(result.matched == 1 && result.differences.count == 1)
}

@Test func aSecondReadingWithProblemsIsNotCompared() {
    var table = reading([row("2026-11-05", "Juniper Cafe", "-7.50")])
    table.issues = ["row 3: check the date"]
    let result = StatementAgreement.compare(text: reading([row("2026-11-05", "Juniper Cafe", "-7.50")]), table: table)
    #expect(!result.agrees && !result.disagrees && result.unavailable != nil)
}

// Image recognition drops the minus sign from one charge in this fixture. The text reading reconciles to the
// printed balance, so the comparison must point at that row and leave the imported rows as the text reader had them.
@Test func aTextPDFIsCheckedAgainstItsPageImages() async throws {
    let url = try #require(Bundle.module.url(forResource: "november", withExtension: "pdf", subdirectory: "Fixtures"))
    let p = try await CardStatementImporter.previewCheckedTwice(data: Data(contentsOf: url), filename: "statement.pdf")
    #expect(p.extractionSource == .native && p.canImport && p.charges == Decimal(string: "107.32"))
    let second = try #require(p.secondReading)
    #expect(second.matched == 3 && second.comparedBalance && !second.datesDiffer)
    #expect(second.differences == [
        .amount(text: .init(date: ImportValue.day("2026-11-12")!, merchant: "Juniper Cafe", amount: Decimal(string: "-21.88")!),
                table: Decimal(string: "21.88")!)])
}

@Test func aCSVHasNoSecondReading() async throws {
    let p = try await CardStatementImporter.previewCheckedTwice(data: Data("date,merchant,amount\n2026-12-05,Juniper Cafe,-7.50".utf8), filename: "a.csv")
    #expect(p.secondReading == nil && p.rows.count == 1)
}
