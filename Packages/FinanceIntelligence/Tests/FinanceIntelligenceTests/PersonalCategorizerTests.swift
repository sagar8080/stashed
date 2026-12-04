import Foundation
import Testing
import FinanceCore
@testable import FinanceIntelligence

@Suite struct PersonalCategorizerTests {
    private func example(_ merchant: String, _ amount: Decimal, _ category: String, personal: Bool = false) -> PersonalCategorizer.Example {
        .init(merchant: merchant, amount: amount, category: category, isPersonal: personal)
    }

    @Test func remembersWhereThePersonPutTheSameMerchant() throws {
        let model = PersonalCategorizer([
            example("SQ *BLUE BOTTLE COFFEE #0423 OAKLAND CA", -6.5, "Coffee", personal: true),
            example("BLUE BOTTLE COFFEE 0912 SAN FRANCISCO CA", -5.25, "Coffee", personal: true),
            example("SAFEWAY #1234", -82, "Groceries"),
        ])
        let guess = try #require(model.guesses(merchant: "TST* BLUE BOTTLE COFFEE BERKELEY CA", amount: -7).first)
        #expect(guess.category == "Coffee")
        #expect(guess.basis == .sameMerchant)
        #expect(guess.isConfident)
        #expect(guess.reason == "You put Blue Bottle Coffee in Coffee twice.")
    }

    @Test func thePersonsChoiceOutweighsTheImportedCategory() throws {
        let model = PersonalCategorizer([
            example("NETFLIX.COM 866-579-7172", -15.49, "Entertainment"),
            example("NETFLIX.COM LOS GATOS CA", -15.49, "Entertainment"),
            example("NETFLIX.COM LOS GATOS CA", -15.49, "Subscriptions", personal: true),
        ])
        let guesses = model.guesses(merchant: "NETFLIX.COM", amount: -15.49)
        #expect(guesses.map(\.category) == ["Subscriptions", "Entertainment"])
        #expect(guesses[1].reason == "2 other Netflix.com transactions are in Entertainment.")
    }

    @Test func guessesFromSharedWordsWhenTheMerchantIsNew() throws {
        let model = PersonalCategorizer([
            example("PHILZ COFFEE 12", -6, "Dining"),
            example("SIGHTGLASS COFFEE", -5, "Dining"),
            example("CHEVRON 0042", -48, "Transport"),
            example("SHELL OIL 5744", -52, "Transport"),
        ])
        let guess = try #require(model.guesses(merchant: "RITUAL COFFEE ROASTERS", amount: -4.5).first)
        #expect(guess.category == "Dining")
        #expect(guess.basis == .similarMerchants)
        #expect(guess.reason == "Merchants named “coffee” are in Dining.")
        #expect(guess.confidence <= 0.8)
    }

    @Test func saysNothingWithoutEvidenceFromTheName() {
        let model = PersonalCategorizer([example("PHILZ COFFEE", -6, "Dining")])
        #expect(model.guesses(merchant: "ZZQ HOLDINGS", amount: -6).isEmpty)
        #expect(PersonalCategorizer([]).guesses(merchant: "PHILZ COFFEE", amount: -6).isEmpty)
    }

    @Test func ignoresRowsThatTeachNothing() {
        let model = PersonalCategorizer([
            example("ACME", -10, "Uncategorized"),
            example("ACME", -10, "Transfer"),
        ])
        #expect(model.isEmpty)
    }

    @Test(arguments: [(Decimal(-4.5), AmountBand.under10), (-10, .under50), (99.99, .under200), (-999.99, .under1000), (-1000, .over1000), (0, .under10)])
    func amountBands(amount: Decimal, band: AmountBand) {
        #expect(AmountBand(amount) == band)
    }
}
