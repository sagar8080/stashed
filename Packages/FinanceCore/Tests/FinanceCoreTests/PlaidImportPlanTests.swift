import Foundation
import Testing
import FinanceCore

private enum PlanFixture {
    static let day = Date(timeIntervalSinceReferenceDate: 810_000_000)

    static func row(_ id: String, _ merchant: String, _ account: String = "statement") -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: account, date: day, merchant: merchant, amount: -10, category: "Other")
    }

    static func plan(_ prior: [LedgerTransaction], incoming: [LedgerTransaction], institution: String = "Bank",
                     mapping: [String: String] = [:], complete: Bool = true, balance: Bool = false,
                     bindings: [TransactionKey: TransactionKey] = [:], removed: [TransactionKey] = []) throws -> PlaidImportPlan {
        let local = FinancialAccount(id: "statement", name: "Card", institution: "Bank", kind: .credit, currency: "USD",
                                     balance: -100, asOf: day)
        let account = FinancialAccount(id: "bank", name: "Card account", institution: institution, kind: .credit,
                                       currency: "USD", balance: -100, asOf: day)
        let delta = PlaidDelta(snapshot: .init(accounts: [account], transactions: incoming), suffixes: ["bank": "1234"],
                               removed: removed, nextCursor: "next", historyComplete: complete)
        let balances: [AccountBalance] = balance ? [.init(accountID: local.id, date: day, amount: local.balance)] : []
        let ledger = LedgerSnapshot(accounts: [local], transactions: prior, balances: balances)
        return try PlaidImportPlan(delta, stored: ledger, suffixes: ["statement": "1234"],
                                   statementRows: Set(prior.map(TransactionKey.init)), mappedAccounts: mapping,
                                   mappedRows: bindings, requested: [:])
    }
}

@Test func plaidReplacementOnlyReleasesTheRetiredBinding() throws {
    typealias F = PlanFixture
    let first = F.row("first", "Bakery"), second = F.row("second", "Bakery")
    let old = TransactionKey(F.row("old", "Bakery", "bank"))
    let retained = TransactionKey(F.row("retained", "Bakery", "bank"))
    let fresh = F.row("replacement", "Bakery", "bank")
    let bindings = [old: TransactionKey(first), retained: TransactionKey(second)]
    let mapping = ["bank": "statement"]
    let plan = try F.plan([first, second], incoming: [fresh], mapping: mapping, bindings: bindings, removed: [old])
    #expect(plan.transactions == [TransactionKey(fresh): TransactionKey(first)])
    #expect(plan.snapshot.transactions == [first])

    // Retiring both leaves two equally good matches. Retiring just one
    // cannot make the same statement posting available to two replacements.
    #expect(throws: PlaidImportError.conflict) {
        try F.plan([first, second], incoming: [fresh], mapping: mapping, bindings: bindings, removed: [old, retained])
    }
    #expect(throws: PlaidImportError.conflict) {
        try F.plan([first, second], incoming: [fresh, F.row("another", "Bakery", "bank")],
                   mapping: mapping, bindings: bindings, removed: [old])
    }
}

@Test func plaidRequiresIndependentAccountEvidenceAndReviewForDifferentInstitutionNames() throws {
    typealias F = PlanFixture
    let statement = F.row("paper", "POS Purchase Bakery")
    let change = F.row("sync", "Bakery", "bank")
    #expect(throws: PlaidImportError.needsReview) {
        try F.plan([statement], incoming: [change], institution: "Bank National Association")
    }
    #expect(throws: PlaidImportError.needsReview) {
        try F.plan([statement], incoming: [], complete: false, balance: true)
    }
    #expect(throws: PlaidImportError.needsReview) {
        try F.plan([statement], incoming: [])
    }
    let plan = try F.plan([statement], incoming: [change])
    #expect(plan.accounts == ["bank": "statement"])
    #expect(plan.snapshot.transactions == [statement])
    #expect(try F.plan([statement], incoming: [], balance: true).accounts == ["bank": "statement"])
}

@Test func plaidConflictsOnUnexplainedEqualAmountsAndAmbiguousPurchaseMultiplicity() throws {
    typealias F = PlanFixture
    let statement = F.row("paper", "Bakery")
    let purchase = F.row("sync", "Bakery", "bank")
    #expect(throws: PlaidImportError.conflict) {
        try F.plan([statement], incoming: [F.row("sync", "Corner Store", "bank")], mapping: ["bank": "statement"])
    }
    #expect(throws: PlaidImportError.conflict) {
        try F.plan([statement, F.row("paper2", "Bakery")], incoming: [purchase])
    }
    #expect(throws: PlaidImportError.conflict) {
        try F.plan([statement], incoming: [purchase, F.row("sync2", "Bakery", "bank")])
    }
    #expect(throws: PlaidImportError.conflict) {
        try F.plan([statement], incoming: [purchase, F.row("sync", "Books", "bank")])
    }
    let separate = try F.plan([], incoming: [purchase, F.row("sync2", "Bakery", "bank")],
                              mapping: ["bank": "statement"])
    #expect(separate.snapshot.transactions.count == 2)
}
