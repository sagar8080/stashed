# Design audit: where the app still diverges

The status of every screen against [DESIGN.md](../../DESIGN.md), as of December 2026. Fix an item, then delete
its line. `Scripts/design-check.sh` already enforces the mechanical rules; these are the ones it cannot judge.

## Done in this pass

- One token set (`App/DesignSystem/`) replaces the two competing style files (`Design.swift`, `OverviewStyle.swift`).
- Palette in OKLCH, verified in four appearances. The app follows the system appearance (forced light mode removed).
- One type scale: 45 ad-hoc font specs, some at 6–9 pt, became ten roles from 11 to 32 pt in two weights.
- Native sidebar (`List` with `.sidebar` style), system sidebar toggle, user's accent colour via an `AccentColor` asset.
- Gain and loss colour restored by meaning (`gain`, `loss`, `Color.change`), always with a sign, a triangle or a
  shape: income green in every ledger, net worth's change as "▲ $2,650 (5.8%) this month", net cash flow coloured
  by sign, green and red candles, green income and red deficit bands in History, red "more" and green "less" spending.
- Each category has one colour and SF Symbol (`CategoryStyle`, `CategoryIcon`): ledger rows, Sankey ribbons and
  labels, budget rows, the History comparison, the import preview.
- Budgets lead with what is left, colour each meter by pace (green, amber, red) with a today marker, say the
  status in words ("On track", "Trending $99 over", "Over by $30"), and give a per-day amount and a month-end estimate.
- Overview cards and the cash-flow comparison measure a running month against the same days of the month before.
- The sidebar lists accounts by type with balances and subtotals, and net worth at its foot; an account opens its transactions.
- Overview opens with four cards: net worth (wider, with its change this month) and the month's income,
  spending and net cash flow, each with its change against last month and a six-month sparkline.
- Summaries preserve fractional amounts. Records use the currency’s precision, with a true minus sign for negative values.
- Today puts the forecast, budgets, review and upcoming payments ahead of monthly analysis. The chart has a low estimate, a selectable date, and previous and next day controls.
- Overview headlines open the corresponding detail. The spending calendar opens the day’s posted spending and identifies net refunds.
- Budget moves preview both limits. A group budget opens all covered categories in Transactions. Savings goals show the amount remaining after halfway.
- Recurring has its own month selection, independent of the ledger. History supports adjustable month selection and identifies months without posted income or spending.
- Tracked capitals, middle-dot strings, arrows on links and decorative dots removed.
- Reduce Motion respected through the motion tokens.

## Open, by screen

### From the finance-app survey (proposed, not started)
- Money type: cents set smaller in headline figures; a tilde on estimates.

### Overview
- **Section spacing** uses literals (22, 13 pt) rather than `Metrics.sectionGap`.
- **Balance movement** still draws a whisker for each month's reported range. Consider a month-end net-worth
  line with the range as a `dataContext` band: position on a common scale reads better than box ends (rationale § 4).
- **Cash-flow diagram** encodes amounts as band widths. The figures beside it carry the exact values; test
  whether aligned bars answer "where did it go" faster before keeping the Sankey as the Overview's main chart.
- `BalanceMovementView` still has local opacity values for the daily trace and its selection chip.

### Transactions
- The search field uses a custom focus border (`TransactionsView.swift`). Use the native search field (`.searchable`) instead.
- Scope tabs are hand-built buttons; a segmented `Picker` is the native control for five mutually exclusive scopes.

### Accounts and Net Worth
- 33 spacing literals and one bordered box in `AccountViews.swift`.

### History
- Check the adjustable month selection with VoiceOver on an archive containing transfer-only months and missing statements.

### Credit cards, Shopping, Insights
- Check each list against "tables before cards".

### Shell and settings
- Every toolbar item should also be a menu command (HIG). "Add data" is (File, ⌘N); the Overview section jumps are not, and the Navigate menu lists only the Finances destinations, not Planning.
- About 260 literal spacing values remain across the feature views (largest: `AccountViews` 33, `CashFlowView` 26,
  `BalanceMovementView` 22, `RecurringView` 22, `StatementImportView` 21). Migrate them screen by screen to `Space`.

## Comparison tasks

[Copilot’s dashboard](https://help.copilot.money/en/articles/6045480-dashboard-tab-overview) and [cash flow details](https://help.copilot.money/en/articles/9682232-cash-flow-tab-overview) informed the path from a headline to the entries behind it. [YNAB’s focused views](https://support.ynab.com/en_us/focused-views-a-guide-BksnNYqLh) informed the prioritization of budgets needing attention.

For a comparative study, use the same synthetic ledger, date range and goal in each product. Rotate product order. Record first-attempt accuracy, time to the correct answer, assistance needed and accidental edits. Keep the participant’s confidence rating separate from accuracy. These tasks describe intended outcomes. A successful automated test alone cannot establish which product people prefer.

| Task | Evidence to check in the Stashed sample |
| --- | --- |
| Identify the next payday and explain today’s allowance. | November 30 balance of $6,840.52 less $23.33 reserved gives $6,817.19 until December 1. |
| Check November spending against the ledger. | The $3,850 headline opens posted spending in November, including refunds. |
| Move $20 of the Dining limit to Groceries without changing the combined plan. | Preview $530 and $720, with the three budgets still totaling $1,650. The four Groceries purchases still total $620. |
| Check December bills, then return to November’s plan. | Recurring shows December in both the picker and calendar. Plan stays in November. |

## How to check a screen

1. `Scripts/design-check.sh` passes.
2. Look at it in light, dark and Increase Contrast, with the system accent set to something other than Multicolor.
3. Turn colour off (Accessibility → Display → Colour Filters → Greyscale): every state should still read.
4. Turn on Reduce Motion: nothing should slide.
5. VoiceOver: the lead figure, the selected item and every chart value are reachable and named.
