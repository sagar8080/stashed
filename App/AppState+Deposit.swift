import Foundation
import FinanceCore
import FinanceStorage
import FinanceIntelligence
import FinanceIntegrations
import CryptoKit

extension ExpectedPay {
    var incident: String {
        let key = "\(account.utf8.count):\(account):\(payer):\(Int(day.timeIntervalSince1970))"
        return Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString()
    }
}

struct DepositEvidence {
    let message: String
    var row: LedgerTransaction?
    var mayVerify = false
}

extension AppState {
    func schedulePayEvidence() {
        payCheckTask?.cancel()
        guard personalReady, let journal, plaid != nil else { payChecks = []; bankGaps = []; return }
        let revision = ledgerRevision, generation = session, now = reference
        payEvidenceDay = Calendar.current.startOfDay(for: now)
        let accounts = Set(plaidAccountIDs.values.joined())
        let ledger = snapshot
        payCheckTask = Task { [weak self] in
            do {
                let (expected, gaps) = try await Self.background {
                    let holidays = PaydayForecaster.usBankHolidays(around: now)
                    let pay = PaydayForecaster.missedPay(in: ledger, asOf: now, holidays: holidays)
                    var discrepancies = [LedgerReconciliation.Mismatch]()
                    for currency in Set(ledger.accounts.filter { accounts.contains($0.id) }.map { $0.currency.uppercased() }) {
                        try Task.checkCancellation()
                        let scope = ReportScope(currency: currency, through: now, accountIDs: accounts)
                        discrepancies += journal.report(scope).reconciliation.balanceMismatches
                    }
                    return (pay, discrepancies)
                }
                guard let self, self.personalReady, self.session == generation, self.ledgerRevision == revision else { return }
                self.payChecks = expected
                self.bankGaps = gaps
            } catch { return }
        }
    }

    func missingPay(_ bank: PlaidDirectory.Bank) -> [ExpectedPay] {
        guard !defaults.bool(forKey: "disablePlaidNotices"), bank.historyComplete else { return [] }
        return payChecks.filter {
            plaidAccountIDs[bank.id]?.contains($0.account) == true && bank.dismissedIncidents?[$0.incident] == nil &&
                (plaidFirstPosting[bank.id]?[$0.account] ?? .distantFuture) < $0.day
        }
    }

    func dismissPay(_ bank: PlaidDirectory.Bank, pay: ExpectedPay) {
        guard personalReady, !isBusy, let store, var directory = plaid,
              let index = directory.banks.firstIndex(where: { $0.id == bank.id }) else { return }
        var dismissed = (bank.dismissedIncidents ?? [:]).filter { $0.value > Date().addingTimeInterval(-60 * 86400) }
        dismissed[pay.incident] = Date()
        directory.banks[index].dismissedIncidents = dismissed
        do { try savePlaid(directory, in: store) }
        catch { errorMessage = "Couldn’t save your dismissal." }
    }

    func feedDelayed(_ id: UUID, since: Date) -> Bool {
        guard let receipt = plaidReceipts[id], receipt.statusKnown, let success = receipt.bankSuccess else { return true }
        return success < since || receipt.bankFailure ?? .distantPast > success
    }

    func bankWarning(currency: String, month: Date? = nil, names: Set<String>? = nil) -> String? {
        guard personalReady, let plaid, !defaults.bool(forKey: "disablePlaidNotices") else { return nil }
        let accounts = Set(snapshot.accounts.filter {
            $0.currency.uppercased() == currency.uppercased() && (names?.contains($0.name) ?? true)
        }.map(\.id))
        let calendar = Calendar.current
        for bank in plaid.banks where bank.connected && !accounts.isDisjoint(with: plaidAccountIDs[bank.id] ?? []) {
            if let pay = missingPay(bank).first(where: { pay in
                accounts.contains(pay.account) && (month.map { calendar.isDate(pay.day, equalTo: $0, toGranularity: .month) } ?? true)
            }) {
                return feedDelayed(bank.id, since: pay.day) ? "Bank data may be delayed." : "Expected deposit not found in posted activity."
            }
            if let month, !calendar.isDate(month, equalTo: reference, toGranularity: .month) { continue }
            if bank.manualSyncRequired == true || plaid.keychainPaused == true { return "Bank updates need attention." }
            if plaidReceipts[bank.id] != nil && feedDelayed(bank.id, since: reference.addingTimeInterval(-36 * 3600)) {
                return "Recent bank activity may be delayed."
            }
        }
        return nil
    }

    func depositEvidence(bank: PlaidDirectory.Bank, account: String, day: Date, amount: Decimal?) async throws -> DepositEvidence {
        guard personalReady, let store, plaidAccountIDs[bank.id]?.contains(account) == true,
              let interval = Calendar.current.dateInterval(of: .day, for: day) else { throw AppIssue.workspaceUnavailable }
        let generation = session, revision = ledgerRevision
        let raw = rawSnapshot, presented = snapshot, hidden = hiddenTransactions, receipt = plaidReceipts[bank.id]
        let days = interval.start..<interval.end
        let delayed = feedDelayed(bank.id, since: interval.start)
        let filtered = !transactionsAllTime && !Calendar.current.isDate(day, equalTo: selectionDate, toGranularity: .month)
        let result = try await Self.background { () -> DepositEvidence in
            let rows = raw.transactions.filter {
                $0.accountID == account && !$0.isPending && days.contains($0.date) && $0.amount > 0 &&
                    (amount == nil || $0.amount == amount)
            }
            if rows.count > 1 { return DepositEvidence(message: "Several credits match. Review this day in Transactions.") }
            if let row = rows.first {
                let source = try store.mappedPlaidKeys(linkID: bank.source).contains(row.ledgerKey)
                let prefix = source ? "Posted in Plaid. " : "Local posting without a matching bank source. "
                if hidden.contains(where: { $0.ledgerKey == row.ledgerKey }) {
                    return DepositEvidence(message: prefix + "Hidden from reports. Review hidden transactions in Transactions.")
                }
                let copies = presented.transactions.filter { $0.accountID == account && ($0.id == row.id || $0.splitParentID == row.id) }
                guard let display = copies.first else { return DepositEvidence(message: prefix + "Excluded from reports. Review its classification.") }
                let label: String
                if copies.count > 1 { label = "Split across multiple categories." }
                else if display.transferPeer != nil || display.economicKind?.isMovement == true { label = "Classified as a transfer." }
                else if !display.contributesToEarningsOrSpending { label = "Excluded from income. Review the purpose." }
                else if CashTotals.isIncome(display) { label = "Included in income." }
                else { label = "Classified outside income. Review the category." }
                return DepositEvidence(message: prefix + label + (filtered ? " Outside the selected month." : ""), row: display)
            }
            let mapping = try store.plaidMapping(linkID: bank.source)
            if receipt?.pending.contains(where: {
                mapping[$0.key.accountID] == account && days.contains($0.date) && (amount == nil || $0.amount == amount)
            }) == true { return DepositEvidence(message: "Awaiting posting. Pending credits stay out of income.") }
            return DepositEvidence(message: delayed ? "The last bank check is earlier or unknown. Sync to check again." :
                "Deposit not found in the available feed. Pending information may be incomplete.", mayVerify: true)
        }
        guard generation == session, personalReady, revision == ledgerRevision else { throw CancellationError() }
        return result
    }

    func checkMissingPay(_ id: UUID) async throws {
        guard let bank = plaid?.banks.first(where: { $0.id == id }), bank.manualSyncRequired != true,
              plaid?.keychainPaused != true, !defaults.bool(forKey: "disablePlaidRepair"),
              !defaults.bool(forKey: "disablePlaidScheduler") else { return }
        guard (bank.throttledUntil ?? .distantPast) <= Date(), bank.categoryRetryAt == nil else { return }
        await payCheckTask?.value
        try Task.checkCancellation()
        guard let pay = missingPay(bank).first(where: { $0.canCheckHistory && bank.checkedIncidents?[$0.incident] == nil }),
              !feedDelayed(id, since: pay.day),
              !rawSnapshot.transactions.contains(where: {
                  $0.accountID == pay.account && $0.amount > 0 && pay.window.contains($0.date) && $0.merchantMatchKey == pay.payer
              }) else { return }
        do {
            _ = try await compareHistory(id, account: pay.account, days: pay.window, amount: nil, incident: pay)
        } catch let error as PlaidKeychainError { throw error }
        catch { try Task.checkCancellation() } // The incremental commit remains authoritative.
    }

    func compareHistory(_ id: UUID, account: String, days: Range<Date>, amount: Decimal?,
                        incident: ExpectedPay? = nil) async throws -> LedgerStore.DepositReplay {
        guard personalReady, let store, var directory = plaid, directory.server == nil, directory.keychainPaused != true,
              let index = directory.banks.firstIndex(where: { $0.id == id && $0.connected }),
              let receipt = plaidReceipts[id], plaidReviews[id] == nil, plaidRecovery[id] == nil,
              !defaults.bool(forKey: "disablePlaidRepair") else { return .review }
        let bank = directory.banks[index], generation = session, revision = ledgerRevision
        guard bank.manualSyncRequired != true, (bank.throttledUntil ?? .distantPast) <= Date(),
              bank.historyComplete, plaidAccountIDs[id]?.contains(account) == true,
              let cursor = try await Self.background({ try store.plaidCursor(linkID: bank.source) }) else { return .review }
        if let incident {
            guard directory.automaticReads == true, bank.checkedIncidents?[incident.incident] == nil else { return .review }
            var checked = (bank.checkedIncidents ?? [:]).filter { $0.value > Date().addingTimeInterval(-60 * 86400) }
            checked[incident.incident] = Date()
            directory.banks[index].checkedIncidents = checked
            try savePlaid(directory, in: store)
        }
        let client = try directory.client(using: plaidExchange, background: incident != nil)
        let replay: PlaidDelta
        do { replay = try await client.sync(linkID: bank.handle, cursor: nil) }
        catch let error as PlaidKeychainError {
            directory.keychainPaused = true
            try savePlaid(directory, in: store)
            throw error
        } catch PlaidRetry.throttled {
            directory.banks[index].retry(.throttled)
            try savePlaid(directory, in: store)
            throw PlaidRetry.throttled
        }
        try Task.checkCancellation()
        guard personalReady, self.store === store, session == generation, ledgerRevision == revision,
              plaid?.id == directory.id, plaid?.banks.contains(where: { $0.id == id && $0.handle == bank.handle }) == true,
              incident == nil || plaid?.automaticReads == true else { throw CancellationError() }
        let commit = !defaults.bool(forKey: "plaidCompareOnly")
        let result = try await Self.background {
            try store.verifyPlaidDeposit(replay, linkID: bank.source, cursor: cursor, revision: receipt.revision,
                                         account: account, days: days, amount: amount, payer: incident?.payer, commit: commit)
        }
        if result == .repaired {
            let (snapshot, edits, history, binding, updated) = try await Self.background {
                (try store.snapshot(), try store.overlay(), try store.imports(), try PlaidWorkspace.accounts(for: bank, in: store),
                 try store.plaidReceipt(linkID: bank.source))
            }
            let prepared = try await preparedLedger(snapshot, overlay: edits)
            try Task.checkCancellation()
            guard personalReady, self.store === store, session == generation else { throw CancellationError() }
            plaidFirstPosting[id] = binding.first
            plaidReceipts[id] = updated
            present(snapshot, overlay: edits, imports: history, preparation: prepared)
        }
        return result
    }

    func trialRefresh(_ id: UUID, confirmed: Bool) async {
        guard confirmed, personalReady, !isBusy, bankHelper != nil,
              !defaults.bool(forKey: "disablePlaidTrialRefresh") else { return }
        _ = await performOperation(protectedAccess: true) { [self] in
            guard let store, var directory = plaid, directory.server == nil, directory.keychainPaused != true,
                  let index = directory.banks.firstIndex(where: { $0.id == id && $0.connected }),
                  plaidReviews[id] == nil, plaidRecovery[id] == nil else { return }
            let bank = directory.banks[index]
            guard bank.manualSyncRequired != true, (bank.refreshCooldown ?? .distantPast) <= Date(),
                  (bank.throttledUntil ?? .distantPast) <= Date() else { return }
            directory.banks[index].refreshCooldown = Date().addingTimeInterval(1800)
            try savePlaid(directory, in: store)
            do {
                let client = try directory.client(using: plaidExchange)
                try await client.requestTrialRefresh(linkID: bank.handle, confirmedFreeTrial: confirmed)
            } catch let error as PlaidKeychainError {
                directory.keychainPaused = true
                try savePlaid(directory, in: store)
                throw error
            } catch PlaidRetry.throttled {
                directory.banks[index].retry(.throttled)
                try savePlaid(directory, in: store)
                throw PlaidRetry.throttled
            } catch {
                throw ProviderError.providerMessage("Refresh unavailable or unconfirmed. Stashed won’t resend it. Use Sync to check activity.")
            }
            try Task.checkCancellation()
            guard self.store === store, plaid?.id == directory.id else { throw CancellationError() }
            if directory.automaticReads != false && !defaults.bool(forKey: "disablePlaidScheduler") {
                directory.banks[index].checkAfterRefresh = Date().addingTimeInterval(30)
                try savePlaid(directory, in: store)
            }
            try await syncPlaidBank(id)
            #if DEBUG
            await PersonalLedgerVerification.reportPay(self)
            #endif
        }
        if personalReady { schedulePlaidCatchUp() }
    }
}
