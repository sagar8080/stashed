import Foundation
import FinanceCore
import Testing
@testable import FinanceCloud

@Suite struct CategoryMentionsTests {
    // Use the same full vocabulary as a new workspace, including overlapping labels.
    @discardableResult
    private func check(_ question: String, include: [String] = [], exclude: [String] = [],
                       merchant: [String] = [], measure: String = "spending") throws
        -> (categories: [String], excludedCategories: [String]) {
        let allowed = Set(MerchantCategorizer.standardCategories.filter { !SpendingCategory.isTransfer($0) } + ["C1", "C10"])
        return try CategoryMentions.validated(question: question, allowed: allowed, measure: measure,
                                              categories: include, excludedCategories: exclude, resolvedWords: merchant)
    }

    @Test func longestCategoryWinsWithoutAddingSubcategories() throws {
        for (name, shadow) in [
            ("Home Insurance", "Insurance"), ("Health Insurance", "Health"), ("Health Insurance", "Insurance"),
            ("Car Insurance", "Insurance"), ("Gas & Electricity", "Gas"), ("Gas & Electricity", "Electricity"),
            ("Interest Charges", "Interest"), ("Unclassified purchases", "Other")
        ] {
            let question = "How much did I spend on \(name) last month?"
            let result = try check(question, include: [name.lowercased()])
            #expect(result.categories == [name])
            #expect(throws: CloudMerchantError.response) { try check(question, include: [shadow]) }
            if name.contains(shadow) {
                #expect(throws: CloudMerchantError.response) { try check(question, include: [name, shadow]) }
            }
        }
        try check("Compare Insurance and Home Insurance", include: ["Insurance", "Home Insurance"])
        try check("Income from Other Income", include: ["Other Income"], measure: "income")
        try check("Which categories changed last month?")
    }

    @Test func exclusionOperatorsDoNotBecomeTheOtherCategory() throws {
        for phrase in ["other than", "except", "without", "excluding", "leave out", "leaving out", "remove", "removing"] {
            let question = "What did I spend \(phrase) Rent and Home Insurance?"
            let result = try check(question, exclude: ["rent", "HOME INSURANCE"])
            #expect(result.categories.isEmpty && result.excludedCategories == ["Rent", "Home Insurance"])
            #expect(throws: CloudMerchantError.response) { try check(question, exclude: ["Rent"]) }
            #expect(throws: CloudMerchantError.response) { try check(question, include: ["Rent", "Home Insurance"]) }
        }
        try check("Other than Other, how much did I spend on Dining?", include: ["Dining"], exclude: ["Other"])
        #expect(throws: CloudMerchantError.response) {
            try check("How much other than Rent?", include: ["Other"], exclude: ["Rent"])
        }
        #expect(throws: CloudMerchantError.response) {
            try check("What about rent excluding rent?", include: ["Rent"], exclude: ["rent"])
        }
    }

    @Test func merchantExceptionIsLimitedToExactlyTheResolvedPhrase() throws {
        let question = "Spending at Example Coffee in November?"
        try check(question, merchant: ["Example", "Coffee"])
        try check(question, merchant: ["example coffee"])
        for missing in [[], ["Example"], ["Coffee"], ["Another", "Coffee"]] {
            #expect(throws: CloudMerchantError.response) { try check(question, merchant: missing) }
        }
        #expect(throws: CloudMerchantError.response) {
            try check(question, include: ["Coffee"], merchant: ["Example Coffee"])
        }
        for query in ["Coffee at Example Coffee?", "At Example Coffee, what did I spend on Coffee?"] {
            try check(query, include: ["Coffee"], merchant: ["Example Coffee"])
            #expect(throws: CloudMerchantError.response) { try check(query, merchant: ["Example Coffee"]) }
        }
        let filtered = "Spending at Example Coffee without Coffee?"
        try check(filtered, exclude: ["Coffee"], merchant: ["Example Coffee"])
        #expect(throws: CloudMerchantError.response) {
            try check(filtered, exclude: ["Rent"], merchant: ["Example Coffee"])
        }
        #expect(throws: CloudMerchantError.response) {
            try check("Spending at Example Coffee on Dining?", merchant: ["Example Coffee", "on Dining"])
        }
    }

    @Test func matchesCompleteLabelsAndPreservesPrivateIDs() throws {
        try check("Spending in otherworldly rentals and bookstores?")
        let result = try check("What did I spend on C10, except C1?", include: ["c10"], exclude: ["c1"])
        #expect(result.categories == ["C10"] && result.excludedCategories == ["C1"])
        #expect(throws: CloudMerchantError.response) { try check("Spending on C10?", include: ["C1"]) }
        #expect(throws: CloudMerchantError.response) { try check("Spending at C1?", merchant: ["C1"]) }
        #expect(throws: CloudMerchantError.response) { try check("What did I spend?", include: ["unavailable"]) }
        #expect(throws: CloudMerchantError.response) { try check("Rent", include: ["Rent", "RENT"]) }
    }

    @Test func explicitFiltersCannotAcquireUnrelatedLabels() throws {
        #expect(throws: CloudMerchantError.response) { try check("Show Rent", include: ["Rent", "Dining"]) }
        #expect(throws: CloudMerchantError.response) { try check("Without Rent", exclude: ["Rent", "Dining"]) }
        let next = try CategoryMentions.validated(question: "What if we exclude Rent?",
            allowed: ["Rent", "Dining", "Groceries"], measure: "spending", categories: ["Groceries"],
            excludedCategories: ["Dining", "Rent"], priorCategories: ["Groceries"], priorExcludedCategories: ["dining"])
        #expect(next.categories == ["Groceries"] && next.excludedCategories == ["Dining", "Rent"])
    }
}
