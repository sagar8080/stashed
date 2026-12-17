# ADR 0002 — Reliable bank synchronization

**Status** Accepted, implementation under validation, 2026-12-16

**Scope** Plaid connections in the unlocked personal workspace, with regression coverage for SimpleFIN, Sandbox and statement imports

**Accounting contract** [ADR 0001](0001-economic-ledger.md)

**Security boundary** [Plaid security review](../plaid-security.md)

## Decision

A successful sync means Stashed committed the changes Plaid supplied. A successful bank check means Plaid reached the institution. Neither proves that a particular paycheck arrived. Show both times and the outcome for each connection. When a deposit is missing, identify the last stage with evidence and give the user one useful next action.

Build the ordinary path with the existing Transactions product. It must work without a new credential, paid refresh, public webhook server, cloud model or statement upload. Keep the bank helper read-only with respect to funds. Preserve explicit sync choices and all workspace lock protections.

## First acceptance test

Use a synthetic checking account with repeated payroll on the 15th and 30th, a second bank and a credit card. Simulate the bank showing a posted deposit while Plaid has an older transaction update.

1. Press **⌘R**. Plaid returns no changes for the first bank. Show **No new entries from Plaid** with the two timestamps. Do not advance the bank-check time from the Mac clock. The second bank updates independently.
2. Return a newer balance without the deposit. Keep the reported balance. Label any supported discrepancy as unexplained. Leave income unchanged.
3. Return a pending credit, then a removal and the posted credit on separate pages. Interrupt the first attempt before commit. Retry from the last committed cursor.
4. After commit, the posted credit appears exactly once in Activity. For a confirmed paycheck, the income change equals the posted amount in Overview, Sankey, History and a newly calculated Ask answer. An expected-pay notice clears. Replaying the same pages, reopening the workspace and importing the same confirmed statement entry leave the totals unchanged.
5. Repeat with a hidden posting, an unresolved purpose, an ambiguous statement match and a filter excluding the account. Each must explain the actual cause locally without exposing a masked name or overriding an edit. Never infer that the employer failed to pay.

## Behavior before this change

| Evidence in the app | Consequence |
| --- | --- |
| [Bank scheduling](../../App/AppState+Bank.swift) sets a shared last-attempt time before fetching. [Workspace lifecycle](../../App/AppState.swift) wakes hourly. | A failed or unrelated attempt can postpone another eligible link for six hours. |
| [Plaid state](../../App/AppState+Plaid.swift) defaults to completing imports only. A category replay error can set the same manual gate used for other failures. | A connected link may stop fetching new postings even though the cursor is usable. |
| [Plaid client](../../Packages/FinanceIntegrations/Sources/FinanceIntegrations/PlaidProvider.swift) reads accounts and transaction pages separately and excludes pending entries. | A balance can move ahead of the posted feed. A clean empty response does not identify the upstream delay. |
| [Encrypted storage](../../Packages/FinanceStorage/Sources/FinanceStorage/PlaidStorage.swift) commits the cursor with the ledger. The app updates link metadata and the displayed projection separately. | An interruption after commit can leave a stale UI or timestamp even if the next delta is empty. |
| [Payday forecast](../../Packages/FinanceIntelligence/Sources/FinanceIntelligence/Payday.swift) recognizes exact alternating days and selects the next future date. | Shifted deposits can break the schedule. Looking ahead alone can skip an overdue occurrence. |

## What the user sees

The Connections list stays compact. Expand a bank to inspect its last check, the next eligible attempt and the outcome. For example, these fictional times illustrate one delayed link and one healthy link.

| Connection | Plaid checked bank | Stashed checked Plaid | Result | Action |
| --- | --- | --- | --- | --- |
| Bank A | Monday, 8 AM | Wednesday, 9 AM | No new entries. Bank data may be delayed. | Find a missing deposit |
| Bank B | Wednesday, 8 AM | Wednesday, 9 AM | 2 new entries | View entries |

A connection with no upstream timestamp reads **Unknown**. A blocked connection shows its recovery action ahead of any delay message. A newer failed bank check stays visible beside the last success. An empty response never clears a pending investigation. Show elapsed time in the user's time zone and retain absolute timestamps for diagnosis.

## Rollout and recovery

The local helper supports status reads and an isolated, foreground-only Trial refresh. Verify the connected team in the [Plaid Dashboard](https://dashboard.plaid.com/) each time. Production credentials alone do not establish plan eligibility. A successful request starts an ordinary pull. When unattended reads are permitted, a second incremental check follows after 30 seconds to catch delayed postings. Manual-only users retain full control. A refresh request never repeats automatically, even after a timeout.

The encrypted directory and per-link settings carry scheduling and receipt state. There is no schema change. To stage a rollout on this Mac, use the following Boolean launch preferences. Omit each override to restore normal behavior.

| Preference set to true | Effect |
| --- | --- |
| `disablePlaidScheduler` | Suspends unattended Plaid checks. Manual Sync remains available. |
| `disablePlaidRepair` | Disables history comparison and recovery. |
| `plaidCompareOnly` | Checks a replay without writing its candidate. |
| `disablePlaidNotices` | Suppresses pay notices and report warnings. |
| `disablePlaidTrialRefresh` | Hides and blocks the optional Trial refresh. |

Roll back features using these switches before reverting the binary. Keep the encrypted ledger and cursor together. Never delete and recreate an Item to troubleshoot a delay.

## Delivery order

### 1. Make a manual sync explainable

Ship first. Extend the fixed [helper operations](../../BankHelper/BankAPI.swift) with a typed status read using [Plaid Item status](https://plaid.com/docs/api/items/#itemget). Return only the Transactions success and failure times and a small set of actionable health states. Keep Item IDs, tokens, account numbers, raw errors and responses inside the helper. Update the XPC allowlist, silent-read policy, fixtures, [privacy gate](../../Scripts/privacy-check.py) and security review together. Older helpers and the legacy relay may report **Bank check unknown**.

Store an encrypted per-link receipt. Separate the last attempt, last committed local check, most recent posted change, balance observation, last successful Plaid transaction check and last failed Plaid check. Include counts for added, changed, removed and matched entries. Keep dates nullable on upgrade. A historical Stashed sync time cannot populate the bank-check field.

Read status before the transaction pull when due, on manual sync and during diagnosis. A failed status read leaves an explicit unknown or dated previous observation. It must not discard a valid delta. Stop the entire profile on an access denial. Never claim a sync covered an upstream change observed only after the pull.

In [Connections](../../App/Features/Accounts/PlaidConnectionView.swift), show **Plaid checked bank**, **Stashed checked Plaid**, and a short outcome for each bank. Show the relevant warning in Overview and Ask sources only when affected. Keep success quiet. Add **Find a missing deposit** with local date, account and optional amount matching. Clear those inputs on lock and never send them to Plaid, analytics or a model.

| Observed evidence | User-facing result and next action |
| --- | --- |
| Authentication paused, relink required or account mapping unresolved | Show the applicable Resume, Reconnect or Review action. Preserve the cursor. |
| Bank check predates the reported posting, or status unavailable | Show the timestamp or unknown state. Offer the next eligible check. |
| Only a pending candidate was returned | Show “Awaiting posting” in the diagnostic. Keep it out of posted totals. |
| A posted row exists locally | Explain whether it was matched, hidden, excluded by filters, marked as movement or left unresolved. Open the matching row or review with masking intact. |
| Recent bank check, no matching row | Say “Deposit not found in the available feed.” Offer verification. Never declare the bank feed complete from a timestamp. |

**Exit check** A successful empty response, an inaccessible bank, a delayed feed and a posted but filtered credit produce distinct outcomes. Unknown timestamps stay unknown. A status request adds no background password prompt.

### 2. Schedule each bank independently

Replace the shared Plaid throttle with a coordinator keyed by workspace session, environment and link. Keep SimpleFIN independent. Serialize protected helper work and coalesce overlapping requests for the same link. Launch, unlock, wake, activation, timer and manual commands all enter the same coordinator. A busy app queues one due check instead of losing it. Recheck permission, workspace generation and link identity before I/O, commit and publication.

- Preserve **Manual only**, **Finish pending imports** and **Finish imports and refresh periodically**. Show the current choice during setup. Offer one explicit opt-in for completed links. Do not upgrade existing permissions silently.
- For periodic links, start with a six-hour interval after a successful check, jittered across banks. Run overdue work at the next eligible unlock. A manual check bypasses the routine interval, respects provider throttling and joins any active request. Show the next eligible time.
- Retry transient network and server failures after approximately 1, 5, 15 and 60 minutes with jitter. Honor longer provider backoff. After that, surface a delayed state and resume at the next ordinary window. Persist retry deadlines across restart. Do not retry a denied authentication, revoked consent, invalid configuration or ambiguous mapping on a timer.
- Separate incremental activity, initial history and category enrichment. A failed category replay must not block valid new transactions. Preserve explicit undo, review and security pauses. A shared Keychain refusal pauses sibling reads until one deliberate **Resume sync** action.
- Stop on lock, sleep or workspace switch. Cancel outstanding work, discard late callbacks and resume only eligible links. No interactive prompts, polling while locked or repeated banners.

**Exit check** With a fake clock, fail one bank, refresh another, interrupt category enrichment, change networks, sleep, unlock and press ⌘R repeatedly. Assert one active pull per link, no lost due work, no alert storm, no cross-provider delay and zero background authentication dialogs.

### 3. Recover safely from interrupted and missing updates

Keep [incremental pagination](https://plaid.com/docs/api/products/transactions/#transactionssync) and the existing expected-cursor check. Collect all pages before applying. Restart a mutated page sequence from its original cursor with a bounded retry budget. Preserve [pending-to-posted transitions](https://plaid.com/docs/transactions/transactions-data/) across pages. Keep only minimal encrypted pending evidence for diagnosis, separate from posted ledger entries. Expire it on removal, replacement, disconnect or a bounded retention deadline. If pending data is unavailable, report that uncertainty.

Commit the successful receipt, ledger changes, cursor and a projection revision together in SQLCipher. Update the receipt even on the existing fingerprint no-op path, without creating a second import batch. Record attempts and failures separately. On restart or an empty sync, rebuild from committed storage when the displayed revision lags. Do not advance a cursor when a page, mapping or commit fails.

For a suspected omission, first check local source mappings, hidden rows, date boundaries and user corrections. If still unexplained, run one bounded read-only replay from the beginning of the available Plaid history into a temporary comparison. Keep the live cursor intact. The existing `applyPlaid` writer acknowledges the delta cursor, so add a dedicated repair transaction sharing its mapping and provenance checks without writing a replay cursor, replacing live balances or applying historical removals. Validate account scope, identity, currency, amount precision and the starting ledger revision. Apply only independently verified missing rows through [PlaidImportPlan](../../Packages/FinanceCore/Sources/FinanceCore/PlaidDelta.swift) and the normal transactional writer. Abort and re-evaluate on concurrent changes. Never infer removals from absence, duplicate a statement match, or match on amount alone. Route conflicts to review. Limit automatic replay to one per unresolved incident for opted-in links. Key incidents by connection, account and expected occurrence or balance interval. Expire temporary comparisons on completion, cancellation or lock. Manual-only links require a deliberate check.

**Exit check** Inject failures before commit, after commit and before UI publication. Verify convergence on reopen, statement overlap, two legitimate equal deposits, stale cursors, removals, account changes, masked merchants, undo and repeated replay. Every posted source contributes at most once.

### 4. Detect discrepancies and expected pay locally

Reuse [ledger reconciliation](../../Packages/FinanceCore/Sources/FinanceCore/LedgerReconciliation.swift) per account, currency and compatible balance interval. Compare closing less opening against signed posted movement, including transfers and hidden postings for balance verification. Exclude pending items. Use exact currency precision. Keep offsetting discrepancies separate. Where the provider supplies only an observation time or mismatched cutoffs, show a possible timing gap and defer any claim of a verified discrepancy. A balance change cannot establish income. The current client dates balances at retrieval. Keep that provenance explicit, even when no institution timestamp is available.

Extend the existing forecaster to track the last unmatched occurrence as well as the next payday. Distinguish calendar anchors from biweekly intervals. Require repeated evidence across multiple cycles, match within a bounded business-day window, handle short months and leap years, and learn early or late shifts from observed history. Use the applicable banking calendar when known. Suppress confident overdue claims when the calendar, coverage or pattern is uncertain. Handle variable amounts, split deposits, bonuses, changed descriptors and multiple employers without amount-only matching.

Show at most one quiet notice per expected occurrence. Prefer a feed-delay warning when the connection is stale. With a recent check, use **Expected deposit not found** and a link to the diagnostic. Resolve on verified posting, allow dismissal and respect merchant masking. Forecasts never write postings, increase available funds, alter net worth or count as income in Ask.

**Exit check** Test the 15th and 30th across February, weekends, holidays and year boundaries, plus a genuinely biweekly stream. Verify no phantom income, duplicate notices or silent rollover past an unresolved payday.

### 5. Add optional on-demand bank refresh

Keep **Sync** as the normal incremental action. Plaid generally checks institutions [one to four times daily](https://plaid.com/docs/transactions/#transactions-updates). Its [Transactions Refresh endpoint](https://plaid.com/docs/api/products/transactions/#transactionsrefresh) requires separate access and has its own fee model. Phases 1–4 must work without it.

Only expose **Request bank refresh** for an explicitly enabled, eligible connection. Explain any applicable cost before dispatch. Never probe eligibility with a billable call. Restrict the helper operation to a user-initiated request, coalesce double clicks, store a cooldown and prohibit automatic resubmission after an ambiguous timeout. On success, retrieve the incremental changes and update status. A refresh can succeed without yielding a deposit. If unavailable, retain normal sync and show the reason. No new payment, transfer or identity permissions.

**Exit check** Cover disabled, unsupported, rate-limited, timed-out, successful-empty and successful-with-posting paths. Assert zero paid calls from timers, startup, repeated ⌘R, retries, forecasts or diagnostics.

### 6. Validate and roll out

1. Start with synthetic fixtures in [bank checks](../../Scripts/BankEngineChecks.swift), [transport tests](../../Packages/FinanceIntegrations/Tests/FinanceIntegrationsTests/PlaidTransportTests.swift), [storage tests](../../Packages/FinanceStorage/Tests/FinanceStorageTests/PlaidStorageTests.swift), [payday tests](../../Packages/FinanceIntelligence/Tests/FinanceIntelligenceTests/ProblemAndPaydayTests.swift) and [workspace checks](../../Scripts/WorkspaceLockChecks.swift). Run the opening scenario through the actual app state and rendered UI.
2. Run `Scripts/verify-bank.sh`, `python3 Scripts/privacy-check.py`, `python3 Scripts/test-privacy.py` and `Scripts/check.sh --ui`. Verify helper endpoint restrictions, no secret or transaction content in logs, sandbox isolation, encrypted migration and rollback. Measure foreground responsiveness on a 10,000-row fixture during sync. Target p95 input feedback below 100 ms and zero background password prompts.
3. Roll out receipts and diagnostics first, then scheduling, repair in comparison-only mode, verified repairs, notices and finally optional refresh. Keep independent switches for scheduling, repair, notices and paid refresh. A rollback disables new work while preserving mappings, cursors, posted transactions and explicit preferences. Rehearse rollback from the additive schema before enabling writes.
4. With explicit permission, verify a real incident locally. Compare the bank posting date, Plaid check time, local committed check, matching source and reporting outcome. Return only the diagnosis. Avoid extra unlock prompts. If a posted transaction is still missing after two business days, retry sync and follow [Plaid’s troubleshooting guidance](https://plaid.com/docs/transactions/troubleshooting/#missing-transactions). Offer a redacted support summary for review. Never submit it automatically.

**Release gate** Reproduce the original symptoms, identify the correct stage in each controlled case, recover a supplied deposit exactly once, and explain unresolved cases without guessing. A real institution can delay or omit a transaction. Stashed must make that uncertainty visible.
