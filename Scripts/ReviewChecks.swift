import FinanceCloud
import FinanceCore
import FinanceIntelligence
import Foundation
import Synchronization
@testable import Stashed

/// Exercise the actual workspace cache with a counter in place of Keychain.
@MainActor private func checkPlanAccess(_ state: AppState, relock: () async -> Void) async throws {
    let access = state.chatGPTAccess
    defer { access.clear() }
    let reads = Mutex(0)
    let registration = ChatGPTRegistration(clientID: "fixture", subject: "example")
    let first = UUID(), second = UUID()
    let loader: @Sendable (UUID, ChatGPTRegistration, ChatGPTAccess?) async throws -> ChatGPTAccess = { _, _, prior in
        if let prior { return prior }
        let number = reads.withLock { $0 += 1; return $0 }
        try await Task.sleep(for: .milliseconds(15))
        return ChatGPTAccess(value: "simulated-\(number)", expiresAt: .now.addingTimeInterval(300))
    }
    let opened = state.session
    func request(_ ref: UUID) async throws -> String {
        try await access.token(reference: ref, registration: registration, workspace: opened, load: loader)
    }
    async let a = request(first)
    async let b = request(first)
    let (one, two) = try await (a, b)
    let next = try await request(first)
    try check(one == two && next == one && reads.withLock { $0 } == 1, "A calculation requested the password again")
    let other = try await request(second)
    try check(other != one, "A bearer crossed accounts")
    access.clear()
    let fresh = try await request(second)
    try check(fresh != other, "A cleared session reused a bearer")
    let started = Mutex(false)
    let pending = Task {
        try await access.token(reference: first, registration: registration, workspace: opened) { _, _, _ in
            started.withLock { $0 = true }
            // Simulate a system dialog returning a grant after cancellation.
            try? await Task.sleep(for: .seconds(3))
            return ChatGPTAccess(value: "late", expiresAt: .now.addingTimeInterval(300))
        }
    }
    try await waitForChat("A synthetic Keychain read never started") { started.withLock { $0 } }
    await relock()
    do { _ = try await pending.value; throw Failure("A late grant survived a lock") }
    catch is CancellationError {}
    _ = try await access.token(reference: first, registration: registration, workspace: opened) { _, _, prior in
        guard prior == nil else { throw Failure("A cancelled read populated the cache") }
        return ChatGPTAccess(value: "expiring", expiresAt: .now.addingTimeInterval(30))
    }
    let renewed = try await request(first)
    try check(renewed != "expiring", "The access cache skipped renewal")
    do {
        _ = try await access.token(reference: first, registration: registration, workspace: opened) { _, _, _ in
            throw CloudMerchantError.keychain
        }
        throw Failure("A failed authorization returned a cached bearer")
    } catch CloudMerchantError.keychain {}
    let blocked = ChatGPTAccessCache(accessLimit: .milliseconds(80))
    do {
        _ = try await blocked.token(reference: first, registration: registration, workspace: opened) { _, _, _ in
            try? await Task.sleep(for: .seconds(2))
            return ChatGPTAccess(value: "expired-request", expiresAt: .distantFuture)
        }
        throw Failure("A delayed Keychain grant outlived the deadline")
    } catch CloudMerchantError.keychain {}
    let recovered = try await blocked.token(reference: first, registration: registration, workspace: opened) { _, _, old in
        guard old == nil else { throw Failure("A late grant populated the session") }
        return ChatGPTAccess(value: "fresh", expiresAt: .distantFuture)
    }
    try check(recovered == "fresh", "Keychain timeout blocked the next request")
    let retry = try await request(first)
    try check(retry != renewed, "A declined grant was retained")
}

/// The Review screen and learning from corrections, against the real encrypted ledger:
/// a rule offered after one correction, suggestions learned from the person's own choices,
/// undo, decisions that survive locking, and nothing learned left in memory after a lock.
/// Every built-in card saves once the blanks its issuer left are filled in, and opens again with the same terms.
@MainActor private func checkCardTerms() throws {
    for template in CardCatalog.all {
        var draft = CardDraft(account: nil, template: template)
        try check((draft.problem(currency: "USD", others: []) == nil) == (template.annualFee != nil && template.points.map { $0.value != nil } ?? true),
                  "\(template.id) didn't ask for what its issuer leaves out")
        if template.annualFee == nil { draft.fee = "95" }
        if template.points != nil, draft.pointValue.isEmpty { draft.pointValue = "0.5" }
        draft.credits = "50"
        guard let card = draft.card(currency: "USD") else { throw NSError(domain: template.id, code: 1) }
        let program = card.earning
        try check(program.rules.count == template.program().rules.count && program.caps.count == template.program().caps.count, "\(template.id) lost terms when saved")
        try check((program.pointValue != nil) == (template.points != nil) && program.creditsUsed == (card.annualFee > 0 ? 50 : nil), "\(template.id) lost its point value or credits")
        let stored = try JSONDecoder().decode(CardProgram.self, from: JSONEncoder().encode(program))
        try check(stored == program && CardDraft(card: card).card(currency: "USD")?.earning == program, "\(template.id) changed when opened again")
    }
    // Terms saved before points existed still read as cash back.
    let old = try JSONDecoder().decode(CardProgram.self, from: Data(#"{"rules":[],"caps":[]}"#.utf8))
    try check(old.pointValue == nil && old.creditsUsed == nil, "Older card terms gained a point value")
}

/// Tags, saved views, bulk changes, splits and the review queue: that they are saved in the encrypted ledger,
/// leave memory on lock, can be undone, and never name a merchant made private.
@MainActor private func checkActivity(_ state: AppState, relock: () async -> Void) async throws {
    let day = Date()
    let account = FinancialAccount(id: "csv:activity", name: "Activity card", institution: "Fixture bank", kind: .credit, currency: "USD", balance: -90, asOf: day)
    func row(_ id: String, _ merchant: String, _ amount: Decimal, account: String = "csv:activity") -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: account, date: day, merchant: merchant, amount: amount, category: "Shopping")
    }
    let source = [row("act-1", "FIXTURE LODGE", -40), row("act-2", "FIXTURE FERRY", -30), row("act-3", "SECRETSHOP CLINIC", -20)]
    let imported = await state.importData(origin: ImportSource(.statement, label: "activity.csv")) { LedgerSnapshot(accounts: [account], transactions: source) }
    try check(imported, "The activity fixture did not import")
    func shown(_ id: String) -> LedgerTransaction? { state.snapshot.transactions.first { $0.id == id } }
    func mine() -> [LedgerTransaction] { state.snapshot.transactions.filter { $0.accountID == account.id }.sorted { $0.id < $1.id } }
    let lodge = try shown("act-1").unwrapped("Missing a row"), clinic = try shown("act-3").unwrapped("Missing a row")

    // Groups kept by an earlier version become tags, and nothing is lost before or after the first change.
    try check(state.updateRecords { $0.taxTags = [lodge.ledgerKey.rowKey: "Education", "9:elsewhereold": "Health"] }, "Could not save an earlier group")
    try check(state.tagBook.taxGroups == state.records.taxTags && state.records.features[TagBook.key] == nil, "Reading tags changed what was saved")
    let trips = try state.addTag("Trips").unwrapped("Could not add a tag")
    try check(state.records.taxTags.isEmpty && state.tagBook.taxGroups[lodge.ledgerKey.rowKey] == "Education" && state.tagBook.taxGroups.count == 2,
              "An earlier group was lost when tags were first saved")

    // One change to several, in one write, undone in one step.
    let tagging = try state.apply(.tag(trips.id, adding: true), to: mine()).unwrapped("Could not tag several")
    try check(tagging.summary == "Tagged 3 transactions Trips." && state.apply(.tag(trips.id, adding: true), to: mine()) == nil, "The tag count was wrong")
    let parts = [SplitLine(category: "Travel", amount: -25), SplitLine(category: "Dining", amount: -15)]
    let splitting = try state.split(lodge, into: parts).unwrapped("Could not split by hand")
    try check(mine().count == 4 && mine().filter { $0.splitParentID == "act-1" }.allSatisfy { state.tagBook.ids(for: $0.ledgerKey).contains(trips.id) },
              "The parts of a split lost its tags")
    let totals = state.tagBook.totals(for: trips.id, in: state.snapshot, through: state.throughToday)
    try check(totals.count == 1 && totals[0].moneyOut == 90 && totals[0].moneyIn == 0 && totals[0].transactions == 3, "A split counted twice in a tag's total")

    let before = state.overlay
    let one = mine().filter { $0.category != "Dining" }
    let moved = try state.apply(.category("Gifts"), to: one).unwrapped("Could not recategorize several")
    try check(moved.summary == "Put 3 entries in Gifts." && mine().map(\.category).sorted() == ["Dining", "Gifts", "Gifts", "Gifts"], "A bulk category reached the wrong rows")
    state.undo(moved)
    try check(state.overlay.edits == before.edits && state.overlay.splits.mapValues { $0.map(\.category) } == before.splits.mapValues { $0.map(\.category) },
              "Undo left part of a bulk change behind")
    try check(state.apply(.note("For the trip"), to: mine()) != nil && mine().allSatisfy { $0.note == "For the trip" }, "A bulk note missed a row")

    // A file with every part's tags.
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try state.exportCSV(mine(), to: file)
    let csv = try String(contentsOf: file, encoding: .utf8)
    try check(csv.contains(",Tags\r\n") && csv.components(separatedBy: "Trips").count == 5 && csv.contains("Tax: Education"), "The export left out tags")

    // Views keep the filters and their order.
    var view = SavedView(name: "Lodging"); view.text = "fixture"; view.tagID = trips.id
    var secret = SavedView(name: "Checkups"); secret.text = "secretshop"
    try check(state.save(view) == nil && state.save(secret) == nil && state.save(SavedView(name: "lodging")) == .taken, "Could not save views")
    state.move(secret, by: -1)
    try check(state.savedViews.map(\.name) == ["Checkups", "Lodging"], "Views did not keep the person's order")

    // Making a merchant private closes every way to its name.
    let revealing = try state.addTag("Secretshop Clinic").unwrapped("Could not add a tag")
    try check(state.setPrivateMerchant(true, for: clinic), "Could not make a merchant private")
    try check(state.savedViews.map(\.name) == ["Lodging"] && state.label(for: revealing) == LedgerOverlay.privateLabel &&
              state.addTag("secretshop clinic") == nil && !state.renameTag(trips.id, to: "Secretshop Clinic"), "A tag or view named a private merchant")
    var later = SavedView(name: "Other"); later.text = "secretsh"
    try check(state.save(later) == .isPrivate && !state.namesPrivateMerchant("Shopping") && !state.namesPrivateMerchant("fixture"),
              "A private search was saved, or an ordinary one refused")
    let notes = state.plan(.note("New"), for: mine())
    try check(notes.privateRows == 1 && notes.changed == 2 && notes.replaced == 2, "A bulk note opened a private merchant")
    try state.exportCSV(mine(), to: file)
    let exported = try String(contentsOf: file, encoding: .utf8)
    try check(!exported.localizedCaseInsensitiveContains("secretshop"), "The export named a private merchant")

    // Everything comes back after a lock, and none of it stays in memory.
    let book = state.tagBook, views = state.feature(SavedViews.self)
    state.lock()
    try check(state.tagBook == TagBook() && state.savedViews.isEmpty && state.reviewQueue.isEmpty && state.lastDecision == nil && state.tagCache?.book.tags.isEmpty ?? true &&
              state.privateNames == nil, "Tags, views or a decision outlived the lock")
    await relock()
    try check(state.personalReady && state.tagBook == book && state.feature(SavedViews.self) == views && state.savedViews.count == 1, "Tags or views did not come back")
    try check(state.setPrivateMerchant(false, for: clinic) && state.savedViews.count == 2, "Showing a merchant again did not bring its view back")

    // Hidden rows can be brought back, together.
    let hiding = try state.apply(.hidden(true), to: mine()).unwrapped("Could not hide several")
    let hidden = state.hiddenTransactions.filter { $0.accountID == account.id }
    try check(hiding.summary == "Hid 3 transactions." && mine().isEmpty && hidden.count == 3 &&
              state.tagBook.totals(for: trips.id, in: state.snapshot).isEmpty, "Hidden rows still counted")
    try check(state.apply(.hidden(false), to: hidden)?.summary == "Restored 3 transactions." && mine().count == 4, "Hidden rows did not come back")
    let removed = try state.removeTag(trips.id).unwrapped("Could not delete a tag")
    try check(state.tagBook.ids(for: lodge.ledgerKey).count == 1, "A deleted tag stayed on a transaction")
    state.undo(removed)
    try check(state.tagBook == book, "Undo did not put the tag back where it was")

    // The same statement again changes nothing; a merge takes tags along; deleting the account forgets them.
    let again = await state.importData(origin: ImportSource(.statement, label: "activity-again.csv")) { LedgerSnapshot(accounts: [account], transactions: source) }
    try check(again && state.tagBook == book, "Importing again lost tags")
    let kept = FinancialAccount(id: "csv:activity-kept", name: "Activity kept", institution: "Fixture bank", kind: .credit, currency: "USD", balance: -90, asOf: day)
    let twin = row("kept-1", "FIXTURE LODGE", -40, account: kept.id)
    let second = await state.importData(origin: ImportSource(.statement, label: "activity-kept.csv")) { LedgerSnapshot(accounts: [kept], transactions: [twin]) }
    try check(second, "The second account did not import")
    let lodgeKey = lodge.ledgerKey, refund = ExpectedRefund(purchase: lodgeKey, amount: 40, markedOn: day), slip = Receipt(merchant: "Fixture Lodge", total: 40)
    try check(state.updateRecords { $0.refunds.append(refund); $0.receipts[lodgeKey.rowKey] = slip; $0.cushions[account.id] = 75; $0.setAsideAccountID = account.id },
              "Could not save what should follow a merge")
    func series(_ account: String, _ merchant: String) -> String { "\(account.utf8.count):" + account + merchant }
    let stopped = try JSONDecoder().decode(CancelledSubscription.self, from: JSONSerialization.data(withJSONObject: [
        "id": series(account.id, "fixture stream"), "accountID": account.id, "merchantKey": "fixture stream", "merchant": "Fixture Stream",
        "category": "Streaming", "currency": "USD", "amount": 9, "perYear": 12, "on": day.timeIntervalSinceReferenceDate]))
    try check(state.updateFeature(SubscriptionBook.self) { $0.cancelled = [stopped]; $0.kinds[series(account.id, "fixture gym")] = false } &&
              state.updateDecisions { $0.bills.insert(series(account.id, "fixture rent")); $0.notBills.insert(series(account.id, "fixture cafe")) },
              "Could not save what was said about recurring charges")
    let summary = await state.mergeAccount(account.id, into: kept.id)
    try check(summary != nil, "Could not merge the accounts")
    let lodgeNow = TransactionKey(accountID: kept.id, transactionID: "kept-1"), ferryNow = TransactionKey(accountID: kept.id, transactionID: "act-2")
    try check(state.tagBook.ids(for: lodgeNow).contains(trips.id) && state.tagBook.taxGroup(for: lodgeNow) == "Education" &&
              state.tagBook.ids(for: ferryNow) == [trips.id] && state.tagBook.ids(for: lodge.ledgerKey).isEmpty, "Tags did not follow a merged account")
    try check(state.records.refunds.map(\.purchase) == [lodgeNow] && state.records.receipts == [lodgeNow.rowKey: slip] &&
              state.records.cushions == [kept.id: 75] && state.records.setAsideAccountID == kept.id, "A receipt, refund or reserve did not follow a merged account")
    let said = state.reviewDecisions
    try check(state.subscriptions.cancelled.map(\.id) == [series(kept.id, "fixture stream")] && state.subscriptions.cancelled.first?.accountID == kept.id &&
              state.subscriptions.kinds == [series(kept.id, "fixture gym"): false] && said.bills.contains(series(kept.id, "fixture rent")) &&
              said.notBills.contains(series(kept.id, "fixture cafe")) && !said.bills.union(said.notBills).contains { $0.hasPrefix(series(account.id, "")) },
              "What was said about a recurring charge did not follow a merged account")
    let merged = state.tagBook, followed = state.records
    await relock()
    try check(state.tagBook == merged && state.records == followed, "What followed the merge was not saved")
    try check(state.updateRecords { $0.refunds = []; $0.receipts = [:]; $0.cushions = [:]; $0.setAsideAccountID = nil } &&
              state.updateFeature(SubscriptionBook.self) { $0 = SubscriptionBook() } && state.updateDecisions {
                  $0.bills.remove(series(kept.id, "fixture rent")); $0.notBills.remove(series(kept.id, "fixture cafe"))
              }, "Could not clear up after the merge")
    let deleted = await state.deleteAccount(kept.id)
    try check(deleted && !state.tagBook.rows.keys.contains { $0.contains("activity-kept") }, "A deleted account left tags behind")

    // Any item can wait. The count, the queue and Home agree, and it comes back on its day.
    await state.prepareReview()
    let queue = state.reviewQueue, count = state.reviewCount
    try check(queue.count == count && Set(queue.map(\.id)).count == count && queue.count > 2, "The queue and the count disagree")
    let urgent = queue.map { if case .problem(let problem) = $0 { problem.label.urgent } else { false } }
    try check(urgent == urgent.sorted { $0 && !$1 }, "Something that can wait came before something that can't")
    for item in queue.filter({ if case .problem = $0 { false } else { true } }).prefix(3) {
        let waiting = try state.putOff(item, days: 1).unwrapped("Could not put an item off")
        try check(state.reviewCount == count - 1 && state.reviewQueue.count == count - 1 && !state.reviewQueue.contains { $0.id == item.id } &&
                  state.reviewCount == state.reviewGroupCount + state.transfersToReview.count + state.possibleProblems.count + state.recurringToReview.count,
                  "An item put off still counted")
        await relock()
        try check(state.reviewCount == count - 1, "An item put off came back after locking")
        state.undo(waiting)
        try check(state.reviewCount == count && state.reviewQueue.map(\.id) == queue.map(\.id), "Undo did not put the item back in its place")
    }
    try check(state.updateFeature(SavedViews.self) { $0 = SavedViews() } && state.updateTags { $0 = TagBook() } && state.records.features[TagBook.key] == nil, "Could not clear up")
}

@MainActor func checkReview(state: AppState, relock: () async -> Void) async throws {
    try checkCardTerms()
    try check(state.personalReady, "Could not open the personal workspace for review")
    try await checkPlanAccess(state, relock: relock)
    try check(state.lockMinutes == 5, "A workspace without a preference lost the standard lock delay")
    state.setLockMinutes(15)
    state.setLockMinutes(0)
    try check(state.lockMinutes == 15, "The lock delay could be disabled")
    try check(parsedMoney("0.001", currency: "USD") == nil && parsedMoney("0.001", currency: "KWD") != nil &&
              parsedMoney("1.01", currency: "JPY") == nil && parsedMoney("1.01", currency: "XYZ") == nil,
              "The amount editor accepted invalid minor units")
    try check(evidenceMoney(Decimal(1) / 1000, "USD") == "0.001 USD", "A draft erased a fraction of a cent")
    let day = Date()
    let card = FinancialAccount(id: "review-card", name: "Review card", institution: "Fixture bank",
                                kind: .credit, currency: "USD", balance: -60, asOf: day)
    func row(_ id: String, _ merchant: String, _ amount: Decimal, _ category: String) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: card.id, date: day, merchant: merchant, amount: amount, category: category)
    }
    let rows = [
        row("review-bb-1", "SQ *BLUE BOTTLE COFFEE #0423 OAKLAND CA", -6, "Uncategorized"),
        row("review-bb-2", "BLUE BOTTLE COFFEE 0912 SAN FRANCISCO CA", -5, "Uncategorized"),
        row("review-bb-3", "TST* BLUE BOTTLE COFFEE BERKELEY CA", -7, "Uncategorized"),
        row("review-philz", "PHILZ COFFEE 12", -6, "Dining"),
        row("review-zzq", "ZZQ HOLDINGS 55821", -6, "Uncategorized"),
        row("review-qxv", "QXV SUPPLY 4417", -45, "Unclassified purchases"),
        row("review-zelle", "ZELLE PAYMENT TO JOHN SMITH CONF# 8823JD", -50, "Uncategorized"),
        // The same charge twice on one day, and a monthly charge, for "Watch for problems" and recurring review.
        row("review-dup-1", "FIXTURE OUTFITTERS 00012345", -54.2, "Shopping"),
        row("review-dup-2", "FIXTURE OUTFITTERS 00012345", -54.2, "Shopping"),
    ] + (0...2).map { months in
        LedgerTransaction(id: "review-stream-\(months)", accountID: card.id,
                          date: Calendar.current.date(byAdding: .month, value: -months, to: day)!,
                          merchant: "FIXTURE STREAMING", amount: -12.99, category: "Subscriptions")
    }
    let imported = await state.importData(origin: ImportSource(.statement, label: "review.csv")) {
        LedgerSnapshot(accounts: [card], transactions: rows)
    }
    try check(imported, "The review fixture did not import")
    let batch = try state.imports.first { $0.source.label == "review.csv" }.unwrapped("The review import was not recorded")
    func group(_ merchant: String) -> ReviewGroup? { state.reviewGroups.first { $0.merchant == merchant } }
    func shown(_ id: String) -> LedgerTransaction? { state.snapshot.transactions.first { $0.id == id } }

    // Navigation prepares both caches in one background pass. The badge counts the same
    // items as the review screen without requesting model answers or rebuilding schedules.
    await state.prepareReview()
    try check(state.reviewIsPrepared && state.learned?.revision == state.ledgerRevision &&
              state.watched?.revision == state.ledgerRevision && state.reviewGroupCount == state.reviewGroups.count,
              "The sidebar did not prepare the current ledger")
    let expectedBills = state.analytics.recurring(asOf: state.throughToday).filter { !state.reviewDecisions.notBills.contains($0.id) }
    try check(state.recurring(asOf: state.throughToday) == expectedBills,
              "Using the prepared schedules changed Recurring")

    // Three descriptors, one merchant, with a guess from a similar merchant the person already has.
    let coffee = try group("Blue Bottle Coffee").unwrapped("Blue Bottle Coffee was not grouped for review")
    try check(coffee.rows.count == 3, "The three Blue Bottle descriptors were not grouped together")
    try check(coffee.suggestion?.category == "Dining" && coffee.suggestion?.basis == .similarMerchants,
              "No suggestion from the similar merchant")
    try check(state.reviewCount == state.reviewGroups.count + state.suggestedTransfers.count + state.possibleProblems.count +
              state.recurringToReview.count, "The review count is wrong")

    // A placeholder is reviewable but cannot teach the model its own answer. Respect a deliberate choice.
    let supply = try group("Qxv Supply").unwrapped("An unclassified purchase never reached Review")
    let unclassified = try shown("review-qxv").unwrapped("Missing the unclassified purchase")
    try check(supply.suggestion == nil && state.ruleOffer(for: unclassified, category: unclassified.category) == nil,
              "An unclassified purchase taught a placeholder or offered a rule")
    try check(state.setCategory(unclassified.category, for: unclassified) && group("Qxv Supply") == nil &&
              state.categorize(supply, as: "Dining") == nil, "A stale suggestion replaced a manual choice")
    try check(!state.reviewIsPrepared, "The badge used the previous ledger revision")
    await state.prepareReview()
    try check(state.reviewIsPrepared && state.reviewGroupCount == state.reviewGroups.count,
              "Preparing an edited ledger left the badge stale")
    try check(state.setCategory(nil, for: unclassified), "Could not clear the placeholder edit")
    let initialRules = state.overlay.rules
    let chosen = CategoryRule(pattern: "QXV SUPPLY", category: unclassified.category)
    try check(state.saveRules(initialRules + [chosen]) && group("Qxv Supply") == nil &&
              state.categorize(supply, as: "Dining") == nil, "Review overwrote an existing rule")
    try check(state.saveRules(initialRules) && group("Qxv Supply") != nil, "Removing a rule did not reopen Review")

    // Correcting one transaction offers a rule for that merchant, and only that merchant.
    let first = try shown("review-bb-1").unwrapped("Missing a Blue Bottle row")
    try check(state.setCategory("Coffee", for: first), "Could not recategorize a row")
    let offer = try state.ruleOffer(for: first, category: "Coffee").unwrapped("No rule was offered after a correction")
    try check(offer.merchant == "Blue Bottle Coffee" && offer.changes == 2, "The rule offer counted the wrong rows")
    try check(state.acceptRuleOffer(offer), "Could not accept the rule")
    try check(["review-bb-2", "review-bb-3"].allSatisfy { shown($0)?.category == "Coffee" }, "The rule did not move the other rows")
    try check(group("Blue Bottle Coffee") == nil, "A categorized merchant is still waiting for review")
    try check(state.ruleOffer(for: first, category: "Coffee") == nil, "A rule was offered again for what a rule already does")

    // What the person chose becomes the strongest evidence.
    let learned = state.categorizer.guesses(merchant: "SQ *BLUE BOTTLE COFFEE #9 PORTLAND OR", amount: -6)
    try check(learned.first?.category == "Coffee" && learned.first?.basis == .sameMerchant &&
              learned.first?.reason == "You put Blue Bottle Coffee in Coffee 3 times.", "The categorizer did not learn the correction")

    // Hiding a merchant must cover every bank spelling, even for a rule or selection made before the change.
    try check(state.setPrivateMerchant(true, for: first), "Could not make the merchant private")
    try check(coffee.rows.allSatisfy { shown($0.id)?.merchant == LedgerOverlay.privateLabel &&
              state.overlay.statementMerchant($0.merchant) == LedgerOverlay.privateLabel },
              "A bank spelling was visible in the ledger or import preview")
    let summaries = try AppState.ruleSummaries(overlay: state.overlay, source: state.rawSnapshot)
    try check(summaries.contains { $0.rule.id == offer.rule.id && $0.pattern == LedgerOverlay.privateLabel &&
              $0.matches == state.rawSnapshot.transactions.count(where: offer.rule.matches) },
              "Asynchronous rule display exposed the original merchant or changed its count")
    try check(state.visiblePattern(for: offer.rule) == LedgerOverlay.privateLabel &&
              state.ruleOffer(for: first, category: "Dining") == nil && !state.acceptRuleOffer(offer) &&
              state.explanation(for: first) == nil &&
              !state.categorizer.guesses(merchant: first.merchant, amount: first.amount).contains { $0.basis == .sameMerchant },
              "A hidden merchant appeared in a rule, charge explanation or personal history")
    for diagnostic in ["Page 1: check the date and amount columns in “\(first.merchant)”.",
                       "Row 1: check the date, description and amount (\(first.merchant)).",
                       "Row 1 · \(first.merchant): duplicate transaction ID."] {
        try check(!state.overlay.statementDiagnostic(diagnostic).contains(first.merchant), "A diagnostic included source evidence")
    }
    try check(state.setPrivateMerchant(false, for: first) && shown(first.id)?.merchant == first.merchant,
              "Hiding a merchant damaged the source row")

    // Accepting a group, then undoing it, leaves the ledger as it was.
    let zzq = try group("Zzq Holdings").unwrapped("The unknown merchant was not grouped")
    try check(zzq.suggestion == nil, "Stashed guessed without evidence")
    let rulesBefore = state.overlay.rules
    let categorized = try state.categorize(zzq, as: "Other").unwrapped("Could not categorize a group")
    try check(shown("review-zzq")?.category == "Other" && group("Zzq Holdings") == nil, "Categorizing did not apply")
    let selected = try shown("review-zzq").unwrapped("Missing the Other entry")
    try check(!state.categorizer.guesses(merchant: selected.merchant, amount: selected.amount).contains { $0.basis == .sameMerchant },
              "Other became the merchant's learned category")
    let selection = LedgerSelection(label: "Zzq Holdings, Other", rows: [selected])
    for allTime in [true, false] {
        try check(state.ledgerEntries(allTime: allTime, selection: selection) == [selected],
                  "Overview lost the selected merchant's entries")
    }
    let parts = LedgerSnapshot(accounts: [card], transactions: [selected]).presented(with: LedgerOverlay(splits: [
        TransactionKey(selected): [.init(category: "Other", amount: -2), .init(category: "Books", amount: -4)]
    ])).snapshot.transactions
    let other = try parts.first { $0.category == "Other" }.unwrapped("Missing the Other split")
    let split = LedgerSelection(label: selection.label, rows: [other])
    let sameID = LedgerTransaction(id: other.id, accountID: "another-card", date: day,
                                   merchant: other.merchant, amount: other.amount, category: "Other")
    try check(parts.count == 2 && (parts + [sameID, selected]).filter(split.includes) == [other],
              "Opening the selected split included another account, the parent, or a sibling")
    state.undo(categorized)
    let restored = try shown("review-zzq").unwrapped("Missing the unknown row")
    let restoredEdit = state.edit(for: restored)
    try check(restored.category == "Uncategorized" && state.overlay.rules == rulesBefore && restoredEdit.category == nil,
              "Undo left changes behind")

    // Leaving a merchant uncategorized is a decision saved in the encrypted ledger.
    let regrouped = try group("Zzq Holdings").unwrapped("Undo did not bring the group back")
    await state.prepareReview()
    let beforeDismissal = state.reviewCount
    let dismissed = try state.dismiss(regrouped).unwrapped("Could not leave a merchant uncategorized")
    try check(group("Zzq Holdings") == nil && state.reviewIsPrepared && state.reviewCount == beforeDismissal - 1,
              "The badge did not reflect a dismissal")
    await relock()
    try check(state.lockMinutes == 15, "The encrypted lock delay was not restored")
    state.setLockMinutes(5)
    try check(state.personalReady && group("Zzq Holdings") == nil && state.reviewDecisions.dismissed.contains(regrouped.id),
              "The review decision did not survive locking")
    state.undo(dismissed)
    try check(group("Zzq Holdings") != nil, "Undoing the dismissal did not bring the merchant back")

    // A model is asked only about merchants history can't place, through the privacy gate,
    // and only once. Its answers are suggestions, labelled with the engine, saved in the ledger.
    try check(state.intelligence.cloudProvider == nil, "Cloud help was on by default")
    let onMac = RecordingEngine(engine: .local(name: "Fixture model"))
    state.testEngine = onMac
    defer { state.testEngine = nil }
    let prepared = try state.prepareSuggestions(for: [supply]).unwrapped("Missing local suggestion request")
    try check(prepared.prepared.request.items.count == 1 && state.setPrivateMerchant(true, for: unclassified),
              "Could not prepare the privacy change")
    try check(group("Qxv Supply") == nil && state.prepareSuggestions(for: [supply])?.prepared.request.items.isEmpty == true &&
              state.categorize(supply, as: "Dining") == nil, "A private merchant re-entered Review from a stale selection")
    await state.send(prepared)
    try check(onMac.requests.withLock { $0.isEmpty } && state.setPrivateMerchant(false, for: unclassified),
              "A prepared request sent a merchant after it became private")
    try check(Set(state.groupsForModel.map(\.merchant)) == ["Zzq Holdings", "Qxv Supply", "Zelle Payment To John Smith"],
              "The model was offered merchants history already places")
    await state.suggestCategories(for: state.groupsForModel)
    let sent = onMac.requests.withLock { $0 }
    try check(sent.count == 1 && Set(sent[0].items.map(\.merchant)) == ["Zzq Holdings", "Qxv Supply"],
              "The engine received something other than the cleaned merchants, or a payment to a person")
    try check(sent[0].items.first { $0.merchant == "Zzq Holdings" }?.band == .under10, "The amount band was wrong")
    try check(!sent[0].categories.contains { ["Income", "Transfer", "Uncategorized"].contains($0) } && sent[0].categories.contains("Dining"),
              "A model was offered income, transfers or Uncategorized as answers")
    try check(!sent[0].preview.contains("55821") && !sent[0].preview.contains("review-") && !sent[0].preview.contains("Review card") &&
              !sent[0].preview.localizedCaseInsensitiveContains("smith"),
              "A descriptor's digits, a transaction ID, an account name or a person's name reached the engine")
    let suggested = try group("Zzq Holdings").flatMap(\.suggestion).unwrapped("The model's answer was not shown")
    try check(suggested.category == "Other" && suggested.basis == .model(.local(name: "Fixture model")) && !suggested.isConfident,
              "The model's suggestion was not labelled with its engine")
    try check(shown("review-zzq")?.category == "Uncategorized", "A model's answer changed the ledger")
    try check(state.groupsForModel.isEmpty, "A merchant would be offered to a model twice")
    try check(state.cloudLog.entries.isEmpty, "A request to a model on the Mac was logged as sent to the cloud")
    await relock()
    try check(state.modelSuggestions.answers[MerchantName.key("ZZQ HOLDINGS 55821")]?.category == "Other",
              "The model's answer was not saved in the encrypted ledger")
    state.clearModelSuggestions()

    // A cloud request is never sent without being shown first, and is logged before it leaves.
    let cloud = RecordingEngine(engine: .claude) { request in
        await MainActor.run { state.cloudLog.entries.first?.request == request }
    }
    state.testEngine = cloud
    await state.suggestCategories(for: state.groupsForModel)
    try check(cloud.requests.withLock { $0.isEmpty }, "A cloud request was sent without the person seeing it")
    let pending = try state.prepareSuggestions(for: state.groupsForModel).unwrapped("No cloud request was prepared")
    try check(pending.prepared.withheld.map(\.reason) == [.personToPerson], "A payment to a person was not held back from the cloud")
    let keep = try pending.prepared.request.items.first { $0.merchant == "Qxv Supply" }.unwrapped("Missing a merchant in the preview")
    await state.send(pending, keepingOnMac: [keep.key])
    let cloudSent = cloud.requests.withLock { $0 }
    try check(cloudSent.count == 1 && cloudSent[0].items.map(\.merchant) == ["Zzq Holdings"], "A merchant the person kept back was sent")
    try check(cloud.loggedFirst.withLock { $0 } == [true], "The request left before it was written to the log")
    try check(state.intelligence.neverSend[MerchantName.key("QXV SUPPLY 4417")] == "Qxv Supply", "Keeping a merchant back didn't add it to Never send")
    await relock()
    try check(state.cloudLog.entries.compactMap(\.request) == cloudSent && state.intelligence.neverSend.count == 1,
              "The cloud log or the Never send list was not saved in the encrypted ledger")
    state.clearCloudLog()
    state.updateIntelligence { $0.neverSend = [:] }
    state.clearModelSuggestions()

    // A possible duplicate reaches Review. "Not a problem" is saved in the ledger and can be undone.
    let duplicate = try state.possibleProblems.first { problem in
        problem.kind == .duplicate && problem.evidence.contains { $0.id == "review-dup-1" }
    }.unwrapped("The duplicate charge was not found")
    try check(duplicate.title == "Possible duplicate charge" && !duplicate.detail.localizedCaseInsensitiveContains("fraud"),
              "A problem was worded as more than possible")
    let setAside = try state.setAside(duplicate).unwrapped("Could not mark a problem as not a problem")
    await relock()
    try check(state.reviewDecisions.notProblems.contains(duplicate.id) && !state.possibleProblems.contains { $0.id == duplicate.id },
              "A problem set aside came back after locking")
    state.undo(setAside)
    try check(state.possibleProblems.contains { $0.id == duplicate.id }, "Undo did not bring the problem back")

    // A snoozed alert stays away until its day, a muted kind stays away, and both survive locking and can be undone.
    let snoozed = try state.snooze(duplicate, days: 7).unwrapped("Could not snooze a problem")
    await relock()
    try check(!state.possibleProblems.contains { $0.id == duplicate.id }, "A snoozed problem came back after locking")
    state.updateDecisions { $0.snoozed[duplicate.id] = Calendar.current.startOfDay(for: state.throughToday) }
    try check(state.possibleProblems.contains { $0.id == duplicate.id }, "A snoozed problem did not come back on its day")
    state.undo(snoozed)
    try check(state.reviewDecisions.snoozed.isEmpty, "Undo left a problem snoozed")
    let muted = try state.mute(duplicate).unwrapped("Could not mute a kind of alert")
    await relock()
    try check(state.reviewDecisions.muted == [duplicate.mute.key: duplicate.mute.name] &&
              !state.possibleProblems.contains { $0.mute.key == duplicate.mute.key }, "A muted alert came back after locking")
    state.undo(muted)
    try check(state.possibleProblems.contains { $0.id == duplicate.id }, "Undo did not bring a muted alert back")

    // A new recurring charge waits in Review. Setting it aside hides it from Recurring; confirming keeps it.
    let series = try state.recurringToReview.first { $0.merchantKey == MerchantName.key("FIXTURE STREAMING") }
        .unwrapped("The monthly charge was not offered for review")
    let notRecurring = try state.setAside(series).unwrapped("Could not set a recurring charge aside")
    try check(!state.recurring(asOf: .now).contains { $0.id == series.id } && !state.recurringToReview.contains { $0.id == series.id },
              "A charge set aside still shows in Recurring or Review")
    state.undo(notRecurring)
    let confirmed = try state.confirm([series]).unwrapped("Could not confirm a recurring charge")
    try check(!state.recurringToReview.contains { $0.id == series.id } && state.recurring(asOf: .now).contains { $0.id == series.id },
              "A confirmed charge is still waiting, or left Recurring")
    state.undo(confirmed)
    try check(state.recurringToReview.contains { $0.id == series.id }, "Undoing a confirmation did not bring the charge back")
    try await checkActivity(state, relock: relock)

    // Preserve legacy workbook searches while new questions use conversations.
    let legacy = LedgerQuestion(reading: QuestionReading(intent: "spending", categories: ["Dining", "Bitcoin"],
        merchantWords: ["coffee"], accounts: ["A1", "Offshore"]), categories: ["Dining"], accounts: ["A1": card.id])
    try check(legacy.categories == ["Dining"] && legacy.accountIDs == [card.id] &&
              state.answer(legacy).rows.contains { $0.id == "review-philz" }, "A stored workbook search stopped working")
    let clean = try state.scrubbedAssistantQuestion("How much did I pay John Smith on card 4111 1111 1111 1111 for coffee since 2026?")
        .unwrapped("No question was prepared")
    try check(!clean.localizedCaseInsensitiveContains("smith") && !clean.contains("4111") &&
              clean.contains("2026"), "The question retained a name or account number, or lost its year")

    // Turning on a developer credential in an older build is never consent
    // to charge a plan. Preserve exclusions and the option to remove old keys.
    let legacySettings = Data(#"{"cloudProvider":"anthropic","answerProvider":"openAI","neverSend":{"old":"Old"}}"#.utf8)
    let migrated = try JSONDecoder().decode(IntelligenceSettings.self, from: legacySettings)
    try check(migrated.answerProvider == nil && migrated.cloudProvider == nil && migrated.neverSend["old"] == "Old",
              "Old credentials authorized a new provider or lost the privacy list")

    // Previewing does not read Keychain, contact the network or require a
    // local model. This reference intentionally has no Keychain item.
    let before = state.intelligence
    let host = UUID()
    state.defaults.set(host.uuidString, forKey: "chatgpt.host.v1")
    let registration = ChatGPTRegistration(clientID: "fixture", subject: "synthetic")
    let profile = ChatGPTAccounts.Profile(id: UUID(), host: host, number: 1, registration: registration,
        credential: UUID(), models: [ChatGPTModel(slug: "first", displayName: "First"),
                                    ChatGPTModel(slug: "second", displayName: "Second")], selection: "first")
    state.updateIntelligence {
        $0.chatGPT.save(profile)
        $0.chatGPT.active = profile.id
        $0.cloudProvider = .chatGPT
        $0.useOnDeviceModel = false
    }
    try check(state.answerProvider == nil && state.assistantEngine?.engine.isCloud == false &&
              state.reviewProvider == .chatGPT, "Review consent was reused to send questions")
    state.updateIntelligence { $0.answerProvider = .chatGPT }
    let samplePage = try state.addWorkbookPage().unwrapped("Could not create a page for approval checks")
    let proposed = try await state.assistantChat(for: samplePage).unwrapped("No plan-backed preview was available")
    let question = "How much did I spend on Dining with Review card?"
    let proposedText = await proposed.prompt(for: question)
    try check(proposed.engine == .openAI && !proposedText.isEmpty && !proposedText.localizedCaseInsensitiveContains("Review card")
              && proposedText.contains("A1") && state.cloudLog.entries.isEmpty,
              "A preview leaked an account or contacted the cloud")
    try check(!proposed.send("A different question", prompt: proposedText), "A preview was replayed for a different question")
    let categoryPreview = state.preview(pending.prepared, engine: .openAI)
    state.selectChatGPTModel("unlisted")
    try check(state.chatGPTSelection?.model == "first", "Used a model not offered to this account")
    state.selectChatGPTModel("second")
    try check(!state.previewIsCurrent(categoryPreview) && !proposed.send(question, prompt: proposedText),
              "Old approval followed the user to a new ChatGPT model")
    let nextChat = try await state.assistantChat(for: samplePage).unwrapped("No second plan preview")
    let privatePreview = await nextChat.prompt(for: question)
    state.updateIntelligence { $0.neverSend["philz coffee"] = "Philz Coffee" }
    try check(!nextChat.send(question, prompt: privatePreview) && state.scrubbedAssistantQuestion("Spending at Philz Coffee?") == nil,
              "A privacy change did not invalidate a preview or exclude a merchant")
    state.defaults.set(UUID().uuidString, forKey: "chatgpt.host.v1")
    try check(state.chatGPTSelection == nil && state.answerProvider == nil && state.reviewProvider == nil,
              "A restored workspace silently reused an account from another device")
    state.defaults.set(host.uuidString, forKey: "chatgpt.host.v1")
    let reference = try profile.credential.unwrapped("No account reference")
    state.forgetSession(UUID(), registration: registration)
    try check(state.chatGPTSelection?.credential == reference, "A stale refresh cleared a different connection")
    state.forgetSession(reference, registration: registration)
    try check(state.intelligence.answerProvider == nil && state.intelligence.cloudProvider == nil &&
              state.intelligence.chatGPT.profiles.first?.registration == registration &&
              state.chatGPTSelection == nil && state.cloudLog.entries.isEmpty,
              "A signed-out registration lost its mapping or remained authorized")
    state.updateIntelligence { $0 = before }
    state.removeWorkbookPage(samplePage)

    // The connection test must operate on its own invented record, even
    // when the personal workspace in this test has unrelated activity.
    let synthetic = Mutex<[String]>([])
    try await ChatGPTConnectionCheck.run(engine: CheckPlanAssistant(fail: false)) { step in
        synthetic.withLock { $0.append(step.sent) }
    }
    let probe = synthetic.withLock { $0 }
    try check(probe.count == 2 && probe[0].contains("2025-10-12") && probe[1].contains("[F1]") &&
              !probe.joined().contains("12.34") && !probe.joined().contains("Review card") &&
              !probe.joined().contains("Example Market"), "Connection test included a local label or exact amount")
    state.testAssistant = SilentPlanAssistant()
    let stalledPage = try state.addWorkbookPage().unwrapped("No synthetic page")
    let stalled = try await state.assistantChat(for: stalledPage).unwrapped("Missing test assistant")
    stalled.setTestDeadline(.milliseconds(100))
    let stalledQuestion = "Show my spending by category."
    let preview = await stalled.prompt(for: stalledQuestion)
    try check(stalled.reviewQuestion(for: preview) == stalledQuestion &&
              stalled.reviewQuestion(for: preview + "!") == nil,
              "Readable approval was not bound to the prepared request")
    try check(stalled.send(stalledQuestion, prompt: preview), "Could not start stalled turn")
    try check(stalled.reviewQuestion(for: preview) == nil, "An already used approval remained visible")
    try await waitForChat("Stalled turn never timed out") { !stalled.isWriting }
    try check(stalled.activeTurn == nil && stalled.turns.last?.problem?.contains("timed out") == true &&
              state.workbook.page(stalledPage)?.entries.count == 1, "Timeout left a live row")
    let again = await stalled.prompt(for: stalledQuestion)
    try check(stalled.send(stalledQuestion, prompt: again), "Timeout blocked retry")
    stalled.stop()
    try check(!stalled.isWriting && stalled.activeTurn == nil, "Stop did not release the composer")
    try await Task.sleep(for: .milliseconds(180))
    try check(state.workbook.page(stalledPage)?.entries.count == 2, "Late callback duplicated a saved turn")
    state.removeWorkbookPage(stalledPage)
    state.testAssistant = CheckPlanAssistant(fail: true)
    let interruptedPage = try state.addWorkbookPage().unwrapped("No page for a broken explanation")
    let interruption = try await state.assistantChat(for: interruptedPage).unwrapped("No test chat")
    let attempted = "How much did I spend this month?"
    let approved = await interruption.prompt(for: attempted)
    try check(interruption.send(attempted, prompt: approved), "A prepared test turn could not start")
    try await waitForChat("Broken explanation never completed") { !interruption.isWriting }
    let interrupted = try state.workbook.page(interruptedPage)?.entries.first.unwrapped("No verified result after interruption")
    guard let interrupted, case .claude(let snapshot) = interrupted.answer else { throw Failure("Missing interrupted chat") }
    try check(snapshot.engine == .openAI && snapshot.problem == ChatGPTAnswerError.evidence.localizedDescription &&
              snapshot.text.isEmpty && snapshot.tables.last?.recordedResult(currency: snapshot.currency) != nil &&
              snapshot.steps.count == 2, "Invalid prose was retained or the checked calculation was lost")
    state.testAssistant = nil
    state.removeWorkbookPage(interruptedPage)
    state.clearCloudLog()

    // Exercise the same conversation, exact rendering and persistence path as
    // the composer, entirely offline. No answer may be saved as a word search.
    let localPage = try state.addWorkbookPage().unwrapped("No local workbook page")
    let local = try await state.assistantChat(for: localPage, local: true).unwrapped("No local assistant")
    let localQuestion = "How much did I spend this month?"
    let promptHere = await local.prompt(for: localQuestion)
    try check(local.send(localQuestion, prompt: promptHere), "Local conversation did not start")
    try await waitForChat("Local answer never finished") { !local.isWriting }
    let localFollow = "What if we exclude Dining?"
    let nextPrompt = await local.prompt(for: localFollow)
    try check(local.send(localFollow, prompt: nextPrompt), "Local follow-up did not start")
    try await waitForChat("Local follow-up never finished") { !local.isWriting }
    let saved = state.workbook.page(localPage)?.entries ?? []
    try check(saved.count == 2 && state.cloudLog.entries.isEmpty, "A local answer was missing or left the Mac")
    for entry in saved {
        guard case .claude(let answer) = entry.answer else { throw Failure("A conversation returned a search") }
        try check(answer.engine?.isCloud == false && !answer.text.isEmpty && answer.problem == nil &&
                  answer.steps.isEmpty && !answer.tables.isEmpty && !answer.removedFigure,
                  "A local financial answer lacked evidence or contained an unverified amount")
    }
    guard case .claude(let followUp) = saved[1].answer else { throw Failure("No follow-up answer") }
    try check(followUp.text.localizedCaseInsensitiveContains("excluding Dining"), "A follow-up discarded the category exclusion")
    await relock()
    try check(state.workbook.page(localPage)?.entries == saved && state.assistantChats.isEmpty,
              "Reopening lost the saved local answer or resumed an old conversation")
    state.removeWorkbookPage(localPage)
    state.clearCloudLog()

    // Claude in Ask Stashed: the question and each tool's reply are logged before they leave,
    // no reply names a merchant or an account or holds an exact amount, and code writes the
    // exact figures and names into the answer.
    let scripted = ScriptedAssistant(state: state, lockMidway: false)
    state.testAssistant = scripted
    defer { state.testAssistant = nil }
    let page = try state.addWorkbookPage().unwrapped("No workbook page was added")
    let chat = try await state.startAssistantChat(page: page).unwrapped("No conversation with Claude started")
    let typed = "Why did I spend more at Philz Coffee? Ask John Smith, card 4111 1111 1111 1111"
    let prompt = await chat.prompt(for: typed)
    try check(!prompt.localizedCaseInsensitiveContains("smith") && !prompt.contains("4111") && !prompt.contains("Review card") &&
              prompt.contains("(credit card)") && prompt.contains("Philz"),
              "The question to Claude kept a name, a card number or an account name, or lost the merchant")
    chat.send(typed, prompt: prompt)
    try await waitForChat("Claude's answer never finished") { !chat.isWriting }
    let turn = try chat.turns.first.unwrapped("The question wasn't kept")
    try check(turn.problem == nil && turn.steps.count == 2, "The conversation failed: \(turn.problem ?? "") (\(turn.steps.count) replies)")
    let sentSteps = state.cloudLog.entries.compactMap(\.step)
    try check(sentSteps.count == 3 && sentSteps.last?.sent == prompt, "The conversation wasn't logged in full")
    try check(scripted.loggedFirst.withLock { $0 } == [true, true, true], "A message left before it was written to the log")
    let replies = sentSteps.dropLast().map(\.sent).joined(separator: "\n")
    for secret in ["philz", "blue bottle", "review card", "fixture", "54.2", "-6", "zelle"] {
        try check(!replies.localizedCaseInsensitiveContains(secret), "A tool's reply to Claude contained “\(secret)”: \(replies)")
    }
    let rendering = chat.render(turn)
    try check(rendering.text.contains("Philz") && rendering.text.contains(Decimal(6).formatted(.currency(code: "USD"))) &&
              !rendering.removedFigure && rendering.figures.count == 1,
              "The answer didn't get the exact figure and name back: \(rendering.text)")
    let kept = try state.workbook.page(page).flatMap(\.entries.first).unwrapped("The answer wasn't kept on its page")
    guard case .claude(let keptAnswer) = kept.answer else { throw Failure("The answer was kept as a search") }
    try check(kept.question == typed && keptAnswer.text == rendering.text && keptAnswer.steps.map(\.sent) == [prompt] + turn.steps.map(\.sent) &&
              keptAnswer.tables.contains { $0.rows.contains { $0.contains(.money(6)) } } && state.workbook.page(page)?.title != Workbook.untitled,
              "The kept answer lost its text, what was sent, or its exact working")
    state.removeWorkbookPage(page)
    state.clearCloudLog()

    // Nothing learned stays in memory once the ledger locks, and a conversation still going
    // when it locks sends nothing more.
    let locking = ScriptedAssistant(state: state, lockMidway: true)
    state.testAssistant = locking
    let latePage = try state.addWorkbookPage().unwrapped("No second workbook page was added")
    let lateChat = try await state.startAssistantChat(page: latePage).unwrapped("No second conversation started")
    lateChat.send("And last month?", prompt: await lateChat.prompt(for: "And last month?"))
    try await waitForChat("The conversation kept going after the lock") { !lateChat.isWriting }
    try check(state.isLocked && locking.refusedAfterLock.withLock { $0 } == true && lateChat.turns.first?.problem != nil,
              "A tool's reply was sent after the ledger locked")
    try check(state.watched == nil && state.workbook == Workbook() && state.assistantChats.isEmpty,
              "Findings, the workbook or a conversation outlived the lock")
    try check(!state.reviewIsPrepared && state.preparedReview == nil &&
              state.learned == nil && state.reviewDecisions == ReviewDecisions() && state.reviewCount == 0 &&
              state.modelSuggestions == ModelSuggestionCache() && state.intelligence == IntelligenceSettings() &&
              state.cloudLog == CloudLog(),
              "Learned state outlived the lock")
    await relock()

    let summary = try await state.undoImport(batch.id).unwrapped("Could not undo the review import")
    try check(summary.removedTransactions == rows.count, "Undoing the review import left rows behind")
    try check(state.saveRules([]), "Could not clear the review rules")

    // Statement-only imports can use consistent merchant history without a
    // model or a Plaid link. An explicit Other is a decision, not a new task.
    let fallback = row("history-fallback", "Fixture Press", -15, "Other")
    let uncertain = row("history-unknown", "Unfamiliar Shop", -24, "Others")
    let history = [1, 2].map { offset in
        LedgerTransaction(id: "history-\(offset)", accountID: card.id, date: day.addingTimeInterval(-86_400 * Double(offset)),
                          merchant: fallback.merchant, amount: -13, category: "Books")
    } + [fallback, uncertain]
    let cloudOnly = RecordingEngine(engine: .claude)
    state.testEngine = cloudOnly
    let accepted = await state.importData(origin: ImportSource(.statement, label: "local-history.csv")) {
        LedgerSnapshot(accounts: [card], transactions: history)
    }
    try check(accepted, "Could not import the local history fixture")
    await state.localPurchaseTask?.value
    try check(shown(fallback.id)?.category == "Books" && state.rawSnapshot.transactions.contains(fallback) &&
              cloudOnly.requests.withLock { $0.isEmpty }, "Import failed to apply local history safely")
    let unchanged = state.ledgerRevision
    state.scheduleLocalPurchaseCategories()
    await state.localPurchaseTask?.value
    try check(state.ledgerRevision == unchanged, "Local categorization republished an unchanged ledger")
    let unplaced = try group("Unfamiliar Shop").unwrapped("An imported catch-all never reached Review")
    let choice = try state.categorize(unplaced, as: "Other").unwrapped("Could not deliberately choose Other")
    try check(group("Unfamiliar Shop") == nil && shown(uncertain.id)?.category == "Other",
              "A personal Other label returned to Review")
    state.undo(choice)
    let localBatch = try state.imports.first { $0.source.label == "local-history.csv" }.unwrapped("Missing local history import")
    _ = try await state.undoImport(localBatch.id).unwrapped("Could not undo the local history fixture")
    await state.localPurchaseTask?.value
}

/// Answers "Other" with medium confidence for every merchant, and keeps what it was sent.
private final class RecordingEngine: MerchantCategorizing {
    let engine: Engine
    let batchSize = 10
    let requests = Mutex<[CategorizationRequest]>([])
    /// Whether each request was already in the cloud log when it arrived.
    let loggedFirst = Mutex<[Bool]>([])
    private let wasLogged: (@Sendable (CategorizationRequest) async -> Bool)?

    init(engine: Engine, wasLogged: (@Sendable (CategorizationRequest) async -> Bool)? = nil) {
        self.engine = engine
        self.wasLogged = wasLogged
    }

    func answers(for request: CategorizationRequest) async throws -> [ModelAnswer] {
        requests.withLock { $0.append(request) }
        if let wasLogged {
            let logged = await wasLogged(request)
            loggedFirst.withLock { $0.append(logged) }
        }
        return request.items.map { ModelAnswer(key: $0.key, category: "Other", confidence: .medium) }
    }
}

/// Stands in for Claude: finds the merchant the question names, asks for its total, and answers
/// with ids, as Claude is told to. Notes whether each message was in the log when it arrived.
private final class ScriptedAssistant: AssistantEngine {
    let engine = Engine.claude
    let state: AppState
    let lockMidway: Bool
    let loggedFirst = Mutex<[Bool]>([])
    let refusedAfterLock = Mutex<Bool?>(nil)

    init(state: AppState, lockMidway: Bool) {
        self.state = state
        self.lockMidway = lockMidway
    }

    func conversation(instructions: String, toolbox: AssistantToolbox) -> any AssistantConversation {
        ScriptedConversation(owner: self, toolbox: toolbox)
    }

    private func wasLogged(_ sent: String) async -> Bool {
        let state = state
        let logged = await MainActor.run { state.cloudLog.entries.first?.step?.sent == sent }
        loggedFirst.withLock { $0.append(logged) }
        return logged
    }

    func answer(_ prompt: String, toolbox: AssistantToolbox) async throws -> String {
        _ = await wasLogged(prompt)
        if lockMidway {
            let state = state
            await MainActor.run { state.lock() }
            do {
                _ = try await toolbox.totals(AssistantFilter(), by: .category)
                refusedAfterLock.withLock { $0 = false }
                return ""
            } catch {
                refusedAfterLock.withLock { $0 = true }
                throw error
            }
        }
        let found = try await toolbox.findMerchants(["philz"])
        _ = await wasLogged(found)
        guard let merchant = found.firstMatch(of: /(M\d+) \(/)?.output.1 else { throw Failure("No merchant id in: \(found)") }
        let totals = try await toolbox.totals(AssistantFilter(merchants: [String(merchant)]), by: .none)
        _ = await wasLogged(totals)
        guard let figure = totals.firstMatch(of: /Total: ≈\S+ \[(F\d+)\]/)?.output.1 else { throw Failure("No total in: \(totals)") }
        return "You spent [\(figure)] at [\(merchant)] this month."
    }
}

private final class ScriptedConversation: AssistantConversation {
    let owner: ScriptedAssistant
    let toolbox: AssistantToolbox

    init(owner: ScriptedAssistant, toolbox: AssistantToolbox) {
        self.owner = owner
        self.toolbox = toolbox
    }

    func send(_ prompt: String) -> AsyncThrowingStream<String, any Error> {
        let owner = owner, toolbox = toolbox
        return AsyncThrowingStream { continuation in
            Task {
                do {
                    let text = try await owner.answer(prompt, toolbox: toolbox)
                    continuation.yield(String(text.prefix(text.count / 2)))
                    continuation.yield(text)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}

@MainActor private func waitForChat(_ message: String, until done: () -> Bool) async throws {
    for _ in 0..<500 {
        if done() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw Failure(message)
}

extension Optional {
    func unwrapped(_ message: String) throws -> Wrapped {
        guard let self else { throw Failure(message) }
        return self
    }
}

private struct SilentPlanAssistant: AssistantEngine {
    let engine = Engine.openAI
    func conversation(instructions: String, toolbox: AssistantToolbox) -> any AssistantConversation { Silent() }
    private struct Silent: AssistantConversation {
        func send(_ prompt: String) -> AsyncThrowingStream<String, any Error> {
            AsyncThrowingStream { _ in }
        }
    }
}

private struct CheckPlanAssistant: AssistantEngine {
    let engine = Engine.openAI
    let fail: Bool
    func conversation(instructions: String, toolbox: AssistantToolbox) -> any AssistantConversation {
        Conversation(toolbox: toolbox, fail: fail)
    }

    private struct Conversation: AssistantConversation {
        let toolbox: AssistantToolbox
        let fail: Bool
        func send(_ prompt: String) -> AsyncThrowingStream<String, any Error> {
            AsyncThrowingStream { stream in
                Task {
                    do {
                        _ = try await toolbox.totals(AssistantFilter(), by: .none)
                        if fail { throw ChatGPTAnswerError.evidence }
                        stream.yield("You spent [F1] this month.")
                        stream.finish()
                    } catch { stream.finish(throwing: error) }
                }
            }
        }
    }
}
