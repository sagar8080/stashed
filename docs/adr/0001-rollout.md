# Implementing ADR 0001

**Status** Implemented in the local app. Release validation remains open. [ADR 0001](0001-economic-ledger.md) defines the accounting rules.

## Implementation and verification

| Phase | Implementation | Local verification |
| --- | --- | --- |
| 1. Journal | [EconomicLedger](../../Packages/FinanceCore/Sources/FinanceCore/EconomicLedger.swift) derives signed postings, decisions and a source index. | [Core tests](../../Packages/FinanceCore/Tests/FinanceCoreTests/EconomicLedgerTests.swift) cover a cross-month transfer, refunds, cyclic transfers and invalid links. |
| 2. Persistence | The additive SQLCipher migration stores evidence, statement identities, ownership, stable allocations and purpose corrections. | Disposable earlier schemas, encrypted backup, reopen, conflicting coverage rollback and undo. |
| 3. Intake | [AutomaticStatement](../../Packages/FinanceIntegrations/Sources/FinanceIntegrations/AutomaticStatement.swift) and [statement intake](../../App/AppState+StatementIntake.swift) read two files at a time, then resolve and commit the accepted group. | Mixed CSV and OFX picker flow, automatic PDF import, duplicate and corrupt files, cancellation and all six incremental account orders. |
| 4. Movements | The journal distinguishes matching, one-sided movement, corrections, principal, interest and unknown purpose. | Equal unrelated purchases, hidden or pending candidates, exact splits and unmatched peers. |
| 5. Reports | [FinancialReport](../../Packages/FinanceCore/Sources/FinanceCore/FinancialReport.swift) scopes the journal. Coverage uses declared dates. Reconciliation checks adjacent closes. | Account gaps, offsetting errors, verified quiet months and the synthetic benchmark below. |
| 6. App | Overview starts on All Time. Separate Sankeys show income and spending or movement between accounts. The shared projection carries purpose into other reports and exports. | The same correction changes Overview, History, Budgets and Ask together. UI checks cover movement filtering, the compatible reader and the one-selection flow. Disposable store checks cover exclusion, restoration, undo and lock. |

The automatic path requires enough evidence to identify the account and verify the import. Readable tabular imports with a balance discrepancy or missing account details are saved as structured drafts in the encrypted workspace. Drafts can be corrected without affecting reports. Resolution posts a validated statement and removes its draft in one transaction. Cross-document conflicts that require further evidence still stay in memory until the workspace locks. After locking, select those files again. A bank feed window or a transaction date range alone cannot establish full statement coverage.

For a local comparison, launch Debug with `-compareReports` and expand **Compare with previous reports** in Overview. This view compares contributions by original transaction for the selected scope. It keeps differences in memory. Use `-legacyReports` on a separate launch to select the compatible presentation path. This switch leaves the database schema and stored evidence intact. It does not restore an older binary.

The [verification guide](../hardening.md) documents private arithmetic checks, restore interruption tests and optimized ingestion benchmarks. **Open release gates** include independent reconciliation against original multi-account statements, a full timing study through the rendered UI and a production rollback rehearsal. The synthetic checks below cannot establish the completeness of a person's records.

## First acceptance test — one drop to Overview

Start with an unlocked, empty personal workspace in a disposable test store. Drop the statements below together in random order. **Stop sending UI input after the drop.** The test passes only when All Time Overview and its Sankey show the expected figures with three automatically identified accounts. Fail on any required prompt, including a first-file review. Repeat with the file picker, with unrelated filenames, and with the same statements added incrementally.

Start in `Packages/FinanceCore/Tests/FinanceCoreTests/EconomicLedgerTests.swift` with fictional records in a single currency and three accounts. Give each account an independently reported opening balance before the first posting and a closing balance for each of two complete calendar months.

| Account | Opening | Month 1 activity | Month 2 activity | Closing |
| --- | ---: | --- | --- | ---: |
| Checking | 80 | Pay +500, transfer to savings −100 on last day | Card payment −50 | 430 |
| Savings | 20 | No activity | Transfer +100 on first day, interest +2 | 122 |
| Card | 0 | Groceries −60 | Refund +10, payment +50 | 0 |

For the incremental run, import checking first. The bank's transaction descriptions identify an own-account savings transfer and a card payment. Give the importer no preassigned account IDs, economic labels, saved rules or confirmed pairs. Then import the card, then savings. Assert the following outcomes after each automatic refresh.

| Evidence available | Expected output |
| --- | --- |
| Checking | Checking change +350 and closing balance 430 reconcile. Show 100 sent to savings and 50 paid to a card. Purchases, savings balance and overall surplus are incomplete. |
| Checking and card | Net groceries 50. The payment route is counted once. The checking change stays +350. Savings income and balance still lack evidence. |
| All three | Income 502, net expenses 50, net savings 452. Checking rises 350 and savings rises 102. Opening wealth 100, closing wealth 552. All three differences are zero. Gross movement is 150. |

Assert month 1 net savings of 440 and month 2 net savings of 12. At the first cutoff, the reported balances sum to 440 (480 checking, 20 savings, −60 card). Another 100 is in transit. The two amounts explain opening wealth of 100 plus net savings of 440. Clearing returns to zero on receipt. The refund stays in month 2 as negative spending. The two months' flows add to All Time. The income and spending diagram must balance in each month, including the month with a refund and no purchases. Trace every ribbon to the exact signed contributions.

Repeat with every import order, an overlapping reimport, undo, restore and a category rename. Compare normalized events, coverage and totals for the same final evidence. Ignore import timestamps and presentation order. Removing the savings statement restores the missing evidence warning while preserving the transfer purpose supported by checking.

## Implementation sequence

### 1. Establish the FinanceCore boundary

- Introduce a pure journal builder that accepts `LedgerSnapshot`, `LedgerOverlay`, ownership, coverage evidence and a versioned policy. Produce immutable events, unresolved items and a source index. Start with the acceptance test above, without changing persistence or UI.
- Extract shared rule and split handling from [Overlay.swift](../../Packages/FinanceCore/Sources/FinanceCore/Overlay.swift). Build from original rows before presentation rewrites categories. Keep `presented(with:)` available for search and editing. Prevent a second match pass from changing the journal.
- Validate balanced events, currency precision and exact source allocation. Invalid inputs retain their original evidence and a review reason. Never silently repair an imbalance.

**Exit** — The journal test passes from parsed statement evidence with an empty overlay. A purchase and its payment produce one expense. Repeating a transfer cycle changes gross movement only.

### 2. Preserve ownership, coverage and decisions

- Extend FinanceIntegrations and [LedgerSynchronizer](../../Packages/FinanceServices/Sources/FinanceServices/LedgerSynchronizer.swift) to pass through available statement boundaries, balance observations, source identifiers and pending replacements. Preserve unknown boundaries for legacy imports. Distinguish a provider fetch window from verified statement coverage.
- Add an additive GRDB migration after `v3-history` in [LedgerStore](../../Packages/FinanceStorage/Sources/FinanceStorage/LedgerStore.swift). Persist only new facts and decisions in SQLCipher. Key account ownership by account ID, evidence intervals by import and account, and economic overrides by `TransactionKey` plus stable split ID. Assign existing splits identities once, independent of their display order. Reuse existing transfer links and rejections.
- Preserve existing user edits and imported amounts. Keep known workspace accounts included by default. Leave unknown counterparties unconfirmed. Validate saved links when either side changes. Update dependent references transactionally on merge, import undo, deletion and manual edits. Detect conflicting overlapping imports instead of resolving them by arrival order.

**Exit** — Migrate disposable v1, v2 and v3 databases, reopen and restore encrypted backups. Verify unchanged records, notes, exclusions and user decisions. Exercise migration failure and interrupted writes. A failed transaction leaves the previous workspace usable.

### 3. Automate mixed statement intake

- Route drag and drop and file selection through the same entry point in [AppState+Import.swift](../../App/AppState+Import.swift). Replace the whole-selection file-type guard with individual outcomes. Move orchestration out of [StatementImportView](../../App/Features/Accounts/StatementImportView.swift) into a cancellable batch coordinator. Keep the existing preview tools available on demand.
- Give FinanceIntegrations a common statement evidence result for PDF, CSV, XLSX, OFX and QFX. Detect layout, date convention, debit and credit columns, account kind and currency. Try local readers automatically. Retain the existing reader agreement and balance checks. Never select a conflicting parse merely because it finishes first.
- Read files concurrently with bounded memory. Use stable document identities and group evidence across the batch before deciding account assignments. Serialize writes against the current workspace revision. Reject stale work on cancellation, lock or workspace switch. Preserve per-file provenance and make batch undo remove only evidence contributed by that batch.
- Replace the single-account policy in [StatementBatch](../../App/Features/Accounts/StatementBatch.swift) with per-document outcomes. Show progress immediately, continue past failures and display one nonblocking receipt with imported, unchanged and unresolved items. Retry retained unresolved evidence when a later import disambiguates it.

**Exit** — A mixed batch with two institutions sharing an account suffix, shuffled pages, a duplicate, a scanned statement and an unreadable file processes every independent valid input. The unreadable file contributes no postings. An ambiguous account cannot change an existing balance. No manual setup, reader selection or approval is needed. Undo and retry reproduce the expected ledger.

### 4. Resolve movements and corrections

- Reuse [ImportOverlap](../../Packages/FinanceCore/Sources/FinanceCore/ImportOverlap.swift) for same-account duplicate candidates. Preserve genuinely distinct equal purchases. Use [TransferMatcher](../../Packages/FinanceCore/Sources/FinanceCore/TransferMatching.swift) across accounts with the stricter evidence requirements in the ADR. Sort ties by stable source identity. Keep contradictory candidates in Review.
- Support confirmed one-sided movements, counterpart arrival, rejected links, purchase refunds, reimbursements, source-backed split payments and principal versus interest. Preserve the evidence trail for each allocation. Avoid guessing the split of a loan installment.
- Bind Review actions to the underlying source keys. Explain the proposed type and the effect of confirmation. A correction must invalidate every dependent report.

**Exit** — Equal unrelated transactions never auto-pair. Hidden or pending peers cannot complete a match. Withdrawal and redeposit, fee-bearing transfers and partial refunds conserve every observed amount. A changed or removed peer cannot leave an orphaned confirmed route.

### 5. Build and compare reports

- Expose one scoped report through `LedgerAnalytics`. Adapt `MonthlyCashFlow`, `TransferBreakdown`, History, `BalanceBridge`, `BalanceComparison` and `LedgerHealth` to consume it. Standardize discrepancy direction across health and balance checks. Preserve distinct zero, unavailable and partial results.
- In [AppState.apply](../../App/AppState.swift) construct one journal per unlocked workspace revision off the main thread. Invalidate on evidence, edit, scope or policy changes. Cache reports by the full scope. Discard late results after a newer revision, lock or workspace switch. Clear the journal and its indexes on lock.
- Compare old and proposed calculations locally in Debug. Explain every changed amount by source and rule. Use synthetic CI fixtures. Keep personal comparisons in memory only, with no uploads, analytics, persistent diffs, screenshots or test artifacts.

**Exit** — Verify dates around midnight, daylight saving, partial months, sparse history, exact timestamp ties, mid-month closes, transfer-only months and two accounts with offsetting errors. Never combine currencies. Benchmark a multi-year ledger against the existing rebuild and report timings. Changing month should reuse the journal.

### 6. Adopt the reports across Stashed

- Update [OverviewReport](../../App/Features/Overview/OverviewReport.swift), Overview, both Sankey views, Net Worth, History and Review. Keep All Time as the default. Show missing accounts and dates beside affected totals. Link to import, confirm ownership or inspect contributing entries. A category drill-down must sum to the selected amount.
- Move budgets, recurring detection, forecasts, Today, savings goals, insights, Ask, reminders and exports onto the same typed contributions where relevant. Audit direct uses of `SpendingCategory.isTransfer`, `CashTotals.isIncome` and raw amount signs. Keep provider parsing and display formatting separate from classification.
- Run the one-drop test in [StatementImportUITests](../../UITests/StatementImportUITests.swift) and verify totals in `Tests/LedgerFlowTests.swift` and `UITests/OverviewUITests.swift`. Verify an optional correction changes every affected view in one revision. Update the user guide and README definitions at cutover.

**Exit** — For a common scope, spending agrees across Overview, History, Budgets and Ask. Forecasts include cash commitments once. Locking during a calculation prevents stale values from appearing after unlock.

## Rebuild benchmark

Run these commands on a development Mac with the Xcode toolchain. The synthetic five-year fixture contains 6,000 postings. Each of 30 iterations checks the expected amount. The benchmark excludes file reading, encrypted storage and rendering.

```sh
mkdir -p build
xcrun swiftc -swift-version 6 -O -whole-module-optimization -parse-as-library \
  Packages/FinanceCore/Sources/FinanceCore/*.swift Scripts/BenchmarkLedger.swift -o build/BenchmarkLedger
build/BenchmarkLedger
```

The initial optimized run on 2026-12-15 measured 63.1 ms at the 95th percentile for the legacy rebuild and balance check, 130.4 ms for the new rebuild and report, and 23.5 ms for a report using an existing journal. These figures describe one development machine under build load. They cannot establish import or rendering latency.

## Responsiveness targets

These are proposed performance budgets to verify before release. Measure from file handoff on a documented baseline Mac, using a release build and synthetic statements. Record the 95th percentile over at least 30 runs per workload, separating cold and warm runs.

| Milestone | Target |
| --- | --- |
| Visible acknowledgement and usable UI | Within 100 ms |
| Updated Overview and Sankey for one native text statement of up to 100 rows | Within 1 second |
| Updated reports for 12 native text statements of up to 1,200 rows total | Within 5 seconds |
| Large archives and scanned PDFs | Show progress within 100 ms and update as files complete. Measure processing time separately by page count. |

Time through the first rendered, reconciled report. A spinner only satisfies acknowledgement. Slow reads continue in the background with cancellation available. Never bypass validation to meet a timing target.

## Cutover and rollback

1. Run `Scripts/check.sh --ui` on a logged-in Mac and `python3 Scripts/privacy-check.py`. Inspect the release bundle with `Scripts/build-release.sh`. Keep all financial examples synthetic and outside the distributed app.
2. Repeat the checking-only comparison locally in the unlocked personal workspace. Verify the source sums, excluded amounts, missing statements and balance differences. Verify real multi-account matching only with corresponding statements available. Record any missing verification explicitly. A checking-only pass cannot certify full coverage.
3. Switch every report through one app-level choice of calculation engine. Block cutover on unexplained differences, data loss, double counting, false completeness or a privacy failure. Retain the previous reader during the validation period.
4. If the new reader fails, revert that choice in the same schema-compatible build, retain all records and decisions and mark unsupported metrics unavailable. Never downgrade a live database or discard edits to make an older binary work. Remove the old calculations in a separate change after rollback and recovery have been exercised.
