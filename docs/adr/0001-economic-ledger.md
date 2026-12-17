# ADR 0001 — Derive financial reports from one balanced ledger

**Status** Implemented locally, release validation pending · **Date** 2026-12-15 · **Scope** FinanceCore and all consumers of financial totals

**Implementation** [Migration plan and acceptance tests](0001-rollout.md)

## Decision

**Adding statements is the only required action in an unlocked personal workspace.** A person can drop a mixed batch or select files once, in any order, starting from an empty workspace. Stashed will identify the accounts, import the evidence, reconcile it and open the updated All Time Overview automatically. No initial account setup, column mapping, sign selection, category assignment, transfer confirmation or final approval is required.

FinanceCore derives a double-entry journal from statement evidence and any optional corrections. Each economic event explains one or more statement rows. All reports will read the same journal and identify the accounts, dates, currency and evidence behind their results.

**Moving money between accounts you own changes where it sits. It contributes zero to income and spending.** An account can be yours even when Stashed has never seen its statement. Missing evidence affects what the app can claim.

Keep the existing encrypted records, import history and edits as the source of truth. Rebuild the journal in memory. Users still work with familiar accounts, categories and transactions.

## Why this decision is needed

A checking statement can reconcile exactly while omitting every purchase made on a card. It can show a deposit into savings without establishing today's savings balance. A balanced Sankey proves arithmetic within the chart. It cannot establish coverage.

Before this change, [Overlay.swift](../../Packages/FinanceCore/Sources/FinanceCore/Overlay.swift) could replace two categories with “Transfer” when linking rows. [CashFlow.swift](../../Packages/FinanceCore/Sources/FinanceCore/CashFlow.swift) and [TransferBreakdown.swift](../../Packages/FinanceCore/Sources/FinanceCore/TransferBreakdown.swift) relied on those labels for totals and routes. A rename or a missing peer can change the apparent meaning. [LedgerHealth.swift](../../Packages/FinanceCore/Sources/FinanceCore/LedgerHealth.swift) describes unconfirmed pairs that can inflate both income and spending.

We need to answer two independent questions. What happened financially? How much of it can we verify?

## From files to Overview

The current [batch importer](../../App/Features/Accounts/StatementBatch.swift) reuses a confirmed account for matching native PDFs. Replace this default with local processing of each document against the whole batch and the existing workspace. Do not send statements to a server or require a model download.

1. **Read immediately.** Acknowledge the drop on the next UI update. Detect each format, extract accounts, dates, currencies, balances and rows, and choose the reader automatically. Use on-device OCR and table recognition when needed. Validate sign conventions, printed totals, dates and independent readings where available. A successful balance check alone cannot disambiguate two interpretations.
2. **Identify accounts.** Use stable institution and account identifiers when present. For masked statements, require a unique combination of institution, account kind, currency, suffix and corroborating evidence such as matching balance continuity or overlapping postings. Create a new account automatically when its identity is clear. Never assign all files to the first account or silently merge existing accounts.
3. **Resolve the batch.** Deduplicate files and postings, classify events, match both sides across documents and recalculate affected history. Use printed breakdowns to allocate fees, principal and interest. Infer recurring patterns independently. Existing corrections take precedence. Never require a person to train the system.
4. **Publish coherent results.** Keep the UI responsive and previous verified figures visible while reading. Commit validated evidence and publish all affected reports for the same revision together. Show what changed, coverage gaps and an optional Undo action. Reimporting the same files must be safe.

**Automatic completion includes partial results.** Separate uncertainty about the source from uncertainty about its meaning.

| Evidence | Automatic outcome |
| --- | --- |
| Reliable account, rows and purpose | Import, classify and include in the appropriate reports. |
| Reliable row, unclear purpose | Record its cash effect once. Show the unresolved amount beside affected partial totals. A known expense with an unknown category still counts as spending. |
| Conflicting readings, ambiguous account, unreadable or locked file | Isolate the affected document or account section before posting. Continue the batch and show the reason in the receipt. Never invent rows, balances or ownership. |
| Later statement supplies the missing evidence | Re-evaluate retained evidence automatically, replace provisional classifications, recompute dependent reports and clear resolved warnings. |

Review is an optional way to inspect or correct results. It never blocks the next file or navigation to Overview. Keep only the necessary structured evidence in encrypted storage. If a file could not be read, the receipt explains that a readable copy is needed. Preserve workspace authentication and clear transient document data on lock.

## Accounting contract

### Ownership and scope

Define the reporting entity as the accounts the person includes in this workspace. Record whether a counterparty is owned, external or unknown. Keep ownership separate from account kind, whether a statement is present, and the current screen filter. Count a shared account once at its included balance. Fractional ownership is deferred.

Resolve events across available history before applying account and period filters. A checking-only view still recognizes a transfer to an owned HYSA. An untracked destination can have a confirmed role without a fabricated account balance. Never merge accounts based on a similar name or suffix alone.

### Journal and evidence

The FinanceCore types have four responsibilities.

| Type | Contract |
| --- | --- |
| `JournalEvent` | Stable identity, economic kind, resolution, evidence and rule version. Owns two or more postings. A recurring schedule describes frequency independently of kind. |
| `Posting` | Account or accounting role, signed `Decimal`, normalized currency, posting day and source reference. Store the original `TransactionKey` and stable split identity for observed amounts. Derived counterparts identify the observation and rule that produced them. |
| `ReportScope` | Workspace revision, included accounts, currency, calendar, time zone, half-open date range and as-of cutoff. All Time is the default. |
| `FinancialReport` | Amounts, contributing postings, exclusions, coverage by metric and reconciliation by account. Drill-downs use these contributions directly, including signed offsets. |

Each event sums to zero per currency. Use positive amounts for asset increases and reductions in debt. Owed balances remain negative, consistent with [Models.swift](../../Packages/FinanceCore/Sources/FinanceCore/Models.swift). Expense postings are positive and income postings negative in the journal. Display income as the negated sum of income postings and spending as the sum of expense postings. Use exact decimal arithmetic at source precision. Round only for display.

| Event | Signed postings | Effect on the person |
| --- | --- | --- |
| Pay received | Checking +500, salary −500 | Income 500 |
| Deposit into HYSA | Checking −100, savings +100 | Internal movement 100 |
| Interest earned | Savings +2, interest income −2 | Income 2 |
| Groceries on a card | Card −60, groceries +60 | Spending 60 on the purchase posting date |
| Card payment | Checking −60, card +60 | Cash and debt both fall by 60 |
| Partial refund | Card +10, groceries −10 | Spending falls by 10 when posted |
| Loan proceeds | Checking +200, loan −200 | Cash and debt both rise by 200 |
| Loan installment | Checking −25, loan +20, interest expense +5 | Spending 5, principal repaid 20 |
| Unidentified withdrawal | Checking −30, unresolved +30 | Cash falls by 30, purpose awaits review |

The unresolved role balances an observed row with unknown purpose. It is excluded from assets, liabilities, income and spending. It cannot absorb a discrepancy between reported balances. Only observed postings can establish account activity. Every included source amount must be consumed exactly once, either whole or by splits summing exactly to the parent.

Treat a confirmed reimbursement like a refund against its expense. Preserve credits across months even if net category spending becomes negative. A salary reversal reduces income. A brokerage contribution moves principal, dividends are income, and documented market changes are valuation changes. Leave unexplained investment changes visible. Never infer gains from a balance gap.

### Resolution and timing

1. Normalize provider signs, identities and currencies once. Retain import provenance. Resolve duplicates within each account before linking movements across accounts. Exclude pending and hidden rows from actuals and matching. Indicate hidden exclusions during reconciliation. Preserve reported balances.
2. Validate explicit decisions and splits first. Respect rejected pairs. Conflicting decisions or invalidated links go to Review. Apply the first applicable user rule, then supported provider evidence and matching, then legacy category hints. Keep category names editable independently of economic kind. A rename alone cannot change totals.
3. Allow automatic pairing only for a unique reciprocal candidate between distinct owned accounts, with opposite equal amounts, matching currency, compatible dates and corroborating transfer evidence. Reuse [TransferMatcher](../../Packages/FinanceCore/Sources/FinanceCore/TransferMatching.swift) for candidates. Amount, timing or a card credit alone is insufficient. Match whole rows or exact allocations supported by the statement.
4. A known one-sided card payment or savings transfer gets a derived clearing counterpart and a missing-statement flag. A plausible but ambiguous movement stays unresolved, with signed amounts visible in Review. A generic payment app label cannot establish ownership. Record why a decision was made and allow correction.
5. Once a peer arrives, replace the derived counterpart with the observed leg for same-day transfers. For different posting days, balance each day through the same clearing account. A departure of 100 posts −100 to checking and +100 to clearing. Receipt posts −100 to clearing and +100 to savings. Both entries share one route, dated by departure. Show the timing difference as in transit, separate from reported balances. Never move a posting across a cutoff.

## What the app can show

| View | Calculation and limits |
| --- | --- |
| Income and spending | Net income less net expenditure gives net savings for a covered period. The Sankey shows earnings, expense categories and the remainder or shortfall. Route excess credits and reversals to the appropriate side. Keep transfers out. With partial coverage, label any balancing remainder as the difference on known entries and link to the missing evidence. |
| Money movement | Sum observed changes in the selected cash accounts. Show transfers, debt settlement and unresolved entries separately. Count a matched route once for gross movement. A selected account can lose cash while consolidated spending stays unchanged. |
| Wealth | Sum signed asset and debt balances at the cutoff, once per account. Label stale or incomplete values with their dates and scope. Explain changes using net savings, evidenced valuation changes, timing and changes in included accounts. Expose any residual. |
| Planning | Budgets use the same net expenses. Forecasts use expected cash postings for the selected accounts. A recurring savings transfer can reduce available checking cash without using a spending budget. Forecasts never enter posted results. |

Keep each currency separate. Cross-currency movements require explicit evidence for both amounts and fees. Defer exchange-rate aggregation, investment lot accounting and tax reporting.

### Coverage is specific to the question

Track declared statement intervals, balance dates, exclusions and unresolved rows by account. Transaction minimum and maximum dates alone cannot prove coverage. A verified zero-activity interval differs from a missing statement.

- **Checking only.** Show reported checking balance, known income, known expenses and visible movements. Identify missing card purchases and savings balances. Suppress an unqualified savings rate, surplus and total net worth. Offer to import the missing statement or review ownership.
- **Balances only.** Dated balances may support wealth for the declared accounts while spending remains unknown.
- **Complete for the selected scope.** Require evidence for every relevant account and interval and no unresolved issue affecting that metric. An account outside a filter differs from a missing statement. Explain partial totals and show what would make them complete.

For each pair of consecutive statement closes, compute **difference = closing − opening − observed activity** over the days after the opening through the closing day. Use the current balance on an exact timestamp tie. Keep earlier postings needed for mid-month closes separate from calendar totals. With fewer than two observations, reconciliation is unavailable. Never let opposite account discrepancies cancel. A zero difference verifies arithmetic only.

## Alternatives and consequences

| Alternative | Reason to decline |
| --- | --- |
| Extend category-name rules in each feature | Easy to ship, but a label cannot represent ownership, two posting dates or a principal/interest split. |
| Store a second mutable journal alongside imports | Faster reads could come at the cost of two histories to reconcile on edits, merge, undo and restore. |
| Require every account before displaying anything | Hides useful verified checking activity and makes incremental onboarding harder. |

The derived journal adds rebuild cost and more explicit review cases. Historical totals can change when evidence improves. Cache by revision, expose each correction's reason, and measure rebuilds before introducing incremental processing. Keep personal data inside the unlocked workspace. The [rollout gates](0001-rollout.md) must pass before replacing current calculations.
