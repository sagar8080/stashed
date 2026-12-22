# Stashed improvement plan

Written December 21, 2026, from a walk through the installed app and a read of the code behind each screen.
Work runs from the smallest fixes to the largest interface changes. Examples are generic on purpose: this
repository keeps real records out.

**Size** is relative. **S** touches one or two files. **M** needs shared code or new tests. **L** changes several screens or the ledger.

| Phase | What changes | Why it comes here |
| --- | --- | --- |
| [0. Baseline](#0-baseline) | Commit the current work | Every later diff stays readable |
| [1. Quick fixes](#1-quick-fixes) | Wrong defaults, labels, wording | Small and independent |
| [2. Connect what is built](#2-connect-what-is-built) | Finished features no screen calls | Most of the logic already exists |
| [3. Figures people can trust](#3-figures-people-can-trust) | Coverage, merchant names, account types | The new screens will repeat these figures |
| [4. Card engine](#4-card-engine) | Real reward terms | The card screen depends on it |
| [5. Shared components](#5-shared-components) | One version of each repeated element | Prevents redesigning each screen twice |
| [6. Screens and navigation](#6-screens-and-navigation) | Fewer, clearer destinations | Built from phase 5 |
| [7. Release check](#7-release-check) | Accessibility, performance, documentation | Covers everything above |

## 0. Baseline

The working tree has 78 modified files and about 20 untracked files and folders on `main`.

- [ ] Move the work to a branch, run `Scripts/check.sh`, and commit it in reviewable pieces.
- [ ] Record a navigation baseline with `Scripts/benchmark-navigation.sh` to compare against in phase 7.

**Done when:** the tree is clean and the checks pass.

## 1. Quick fixes

Status: written on the `inapp_improvements` branch. Each item can ship alone. They are listed in suggested order.

| # | Problem | Fix | Where | Size |
| --- | --- | --- | --- | --- |
| 1.1 | Today can open on a savings account and call its whole balance "safe to spend" | Prefer checking, as Pulse already does. Move that choice into one shared function | `TodayView.swift:135,165`, `PulseReport.swift:195` | S |
| 1.2 | A card bonus set on a group such as Food never applies to Dining or Groceries | Match with `CategoryCatalog.covers`, as budgets do, including the person's own group placements. An exact category beats its group | `Rewards.swift:22` | S |
| 1.3 | Two cards from different banks can both read "Credit Card" in pickers | Show bank, name and last four digits | `PlanEditor.swift:82`, `TransactionsView.swift:189`, `HistoryView.swift:322`, `WealthStudio.swift:45`, `BankActivityView.swift:134` | S |
| 1.4 | Accounts cannot be renamed, although the function exists | Add Rename to the expanded account row | `AccountViews.swift`, `AppState+Ledger.swift:403` | S |
| 1.5 | Many categories share one generic grid symbol | Fall back to the group's symbol before the grid. Add symbols for the common ones: Superstores, Online Marketplaces, Bars, Rideshare, Electronics | `CategorySymbols.swift:38` | S |
| 1.6 | One list mixes amounts with and without cents | Pass `cents: true` for records, as the design system requires | `PulseSpending.swift:73`, `PulseDrivers.swift:128` | S |
| 1.7 | Goals' empty state offers "Manage goals" when there are none | Say "Add a goal" and open the editor directly | `PulseGoals.swift:84` | S |
| 1.8 | The retirement simulation runs on invented defaults and a zero balance, then reports a failing result | Show the form first. Simulate once there is a balance or an edited assumption | `WealthStudio.swift:375` | S |
| 1.9 | "Compare card rewards" sits under "How far could my cash go?" | Give card rewards its own heading | `MoneySignals.swift:81,111` | S |
| 1.10 | Opportunities leads with a large $0.00 before anything is chosen | Lead with the categories to trim. Show the total after the first choice | `PulseGoals.swift:95` | S |
| 1.11 | Accounting terms: "excess refunds", "net credits", "one-sided groups" | Use one phrase, "refunds beyond this month's purchases", and "transfers with one side missing" | `PulseSpending.swift:18,108`, `CashFlowView.swift:131`, `OverviewHighlights.swift:251` | S |
| 1.12 | The bank status line strings up to six facts together with commas | Lead with the one that needs action and put the rest inside the disclosure | `MovementRoutes.swift:66` | S |

**Done when:** 1.1 and 1.2 have failing tests that now pass, and the rest are checked in light and dark at the minimum window size.

## 2. Connect what is built

These functions exist, but no screen calls them. Confirm each still works before adding an entry point.

| # | Feature | Entry point | Existing code | Size |
| --- | --- | --- | --- | --- |
| 2.1 | Suggested budgets | Budgets' empty state: suggestions from past spending, each with its reason and one-click accept | `AppState+Foresight.swift:258,266` | S |
| 2.2 | Notes on a transaction (search already covers notes) | Transaction inspector | `setNote` | S |
| 2.3 | Rename a merchant | Transaction inspector and Review | `renameMerchant` | S |
| 2.4 | Edit or delete an entry added by hand | Transaction inspector, only for those entries, with Undo | `updateTransaction`, `deleteTransaction`, `isHandEntered` | M |
| 2.5 | Undo a wrong transfer match | Transaction inspector | `endTransfer` | S |
| 2.6 | Export to CSV | File menu and Transactions, following the current filters. Say the file is not encrypted | `exportCSV` | S |
| 2.7 | Track an expected refund | Inspector action on a purchase. Overdue refunds appear in Review | `expectRefund`, `refundStatuses`, `forgetRefund` | M |
| 2.8 | Monthly recap | A card on the home screen in the first week of a month | `monthlyRecap` | M |
| 2.9 | Upcoming renewals | Recurring, above the calendar | `upcomingRenewals` | S |

`payoffPlans`, `debtAccountsNeedingTerms`, `searchResults` and `problemInsights` also have no callers, and other code
appears to do their jobs. Confirm that, then remove them.

**Done when:** each feature has a UI test and a line in the [guide](guide.md), and no unused entry points remain in `AppState`.

## 3. Figures people can trust

| # | Problem | Fix | Size |
| --- | --- | --- | --- |
| 3.1 | When a card's history starts before the checking account's, months without any income account read as red deficits, and All Time totals mix the two periods | Track which account kinds posted each month. Show those months as "income not recorded", leave them out of averages, and start All Time cash flow at the first month both sides are covered | M |
| 3.2 | Record coverage marks a month complete if any account posted | Show coverage per account, so gaps are visible | M |
| 3.3 | Raw bank text such as `DES:PAYROLL ID:` appears as a merchant name | Strip bank codes for display. Keep the original in the inspector | S |
| 3.4 | Cash runway disappears if any one balance is not from today | Accept recent balances, state the oldest date used and label the result as an estimate | S |
| 3.5 | A brokerage reported as savings is missing from Investments | Let people correct an account's type, and keep that choice across syncs | M |

**Done when:** each has a reconciliation test in `DataQualityTests` using invented records, as [the design system](../DESIGN.md) requires.

## 4. Card engine

Today a card has one base rate, one bonus category and one monthly cap. Many real cards need more.

- [ ] **4.1 Terms (M).** Several earning rules per card. Each has categories, a rate, dates, an optional activation and included or excluded merchants. Migrate saved cards without changing their results.
- [ ] **4.2 Caps (M).** Monthly, quarterly or yearly, and shared between rules.
- [ ] **4.3 Real value (M).** Judge a fee by what the card earns beyond the next-best card, not by its total cashback.
- [ ] **4.4 Check against reality (M).** Compare estimates with the cashback deposits already in the ledger, and show the difference.
- [ ] **4.5 Catalog (L).** Card terms ship inside the app, each with a source link and a "checked on" date. Nothing is looked up online, because that would reveal which cards someone holds. Start with a few cards and mark stale terms.

**Done when:** a two-rate card with a shared quarterly cap and a rotating card with an excluded merchant both match results worked out by hand.

## 5. Shared components

| # | Component | Replaces | Size |
| --- | --- | --- | --- |
| 5.1 | **Account label**: bank, name, last four digits, type symbol | Plain names in rows, pickers and filters | S |
| 5.2 | **Empty state**: what this shows, what is missing, one action, and a preview from the person's own data where possible | Single sentences in Budgets, Savings, Credit Cards and Goals | M |
| 5.3 | **Coverage note**: which accounts and dates a figure includes | Separate wording on History, Overview, Insights and Ask | M |
| 5.4 | **Period control**: one month and range picker in one place | Several controls. Cash flow has none | M |
| 5.5 | **Attention row**: problem, reason, one action | Different rows in Today, Review, Overview and Pulse | M |
| 5.6 | **Stat card**: one height, one change line, optional trend | Uneven cards on Overview | S |
| 5.7 | **Transaction inspector**: category, note, merchant name, transfer, refund and receipt in one order | Actions added one at a time in phase 2 | M |

**Done when:** each is documented in `DESIGN.md`, passes `Scripts/design-check.sh`, works with VoiceOver and keyboard, and has replaced the old versions.

## 6. Screens and navigation

There are 22 destinations. Several overlap: Goals and Savings, Accounts and Net Worth, Insights and Patterns, and
Pulse, Overview and Today. Budgets, Recurring and Credit Cards are reachable only through All screens, the Navigate menu or links.

### 6.1 Navigation (L, needs a decision)

| Proposed | Brings together |
| --- | --- |
| **Home** | Pulse, Today, the summary from Overview |
| **Activity** | Transactions, Review, Categories, Imports |
| **Spending** | Spending, Cash flow, Insights, Patterns, History |
| **Plan** | Budgets, Goals, Savings, Recurring, Opportunities |
| **Cards** | Credit Cards, Shopping |
| **Accounts** | Accounts, Net Worth |
| **Investments** | Holdings, Growth, Debt payoff, Retirement |
| **Ask** | Ask Stashed |

This changes the pinned items and All screens panel set out in `DESIGN.md`, so update that first. Keep existing
shortcuts and links working. Move one group at a time.

### 6.2 Screens, in build order

1. **Budgets (M).** Suggestions, then what is left and how long it must last.
2. **Cards (L).** Replaces Credit Cards and Shopping.
   - Setup: list linked cards by bank and ask "Which card is this?"
   - Lead: a short "use this card for" list.
   - Then: earned and missed by category, cap remaining, and keep, downgrade or cancel for each card with its reasoning.
   - The purchase calculator becomes a small tool inside this screen.
   - Reminders only when a cap is nearly used, a quarter needs activating or a fee is due.
3. **Home (L).** What is safe to spend, what needs attention, what is due, then net worth. Artwork gives way to real content once there is any.
4. **Accounts (M).** One screen for balances, coverage, renaming, type and history.
5. **Spending (L).** One period control for every chart, and one path from total to category to merchant to transaction.
6. **Imports (M).** Suggest the destination account, show readable merchant names, and list only the entries that need a decision first.
7. **Investments (M).** Assumptions before results, with nothing simulated from placeholder numbers.

### 6.3 Later

- Replay the past year against a card the person does not hold, with any welcome bonus shown separately. No affiliate links.
- Let Ask answer "Which card should I use for groceries?" from the same engine.

**Done when:** the comparison tasks in [the interface review](design/audit.md) take no more steps than before, and every screen passes its checks.

## 7. Release check

- [ ] `Scripts/check.sh --ui`, `Scripts/verify-hardening.sh` and `Scripts/benchmark-navigation.sh`, compared with phase 0.
- [ ] VoiceOver, keyboard only, greyscale, Reduce Motion and Increase Contrast on every changed screen.
- [ ] A new, empty workspace and a large invented ledger.
- [ ] Guide, README and release notes updated.

## Decisions needed

| Decision | Recommendation | Needed before |
| --- | --- | --- |
| Reduce 22 destinations to 8? | Yes, one group at a time | 6.1 |
| Which cards does the catalog start with? | The ones you hold, then a few common ones | 4.5 |

## Not in this plan

Points and miles valuations, a card marketplace, and moving money. Each adds upkeep or risk without improving the screens above.
