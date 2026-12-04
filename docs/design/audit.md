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
- Summaries in whole units, records in cents, the true minus sign throughout.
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
- The search field is hand-drawn with a 5 pt bordered box (`TransactionsView.swift`). Use the native search field (`.searchable`) instead.
- Scope tabs are hand-built buttons; a segmented `Picker` is the native control for four mutually exclusive scopes.

### Accounts and Net Worth
- 33 spacing literals and one bordered box in `AccountViews.swift`.

### Recurring
- The payment calendar uses fixed 43 pt rows with 5 and 8 pt padding; move them to `Space`.

### History
- The selected-month panel (`HistoryCoverage.swift`) draws bordered coverage cells; the legend swatches use 0.7 pt strokes. Move to `rule` hairlines.
- The chart is one VoiceOver element with a summary label. Expose months as focusable elements like the balance chart does.

### Budgets
- Overspending says "Over by $30". Offer "cover from…" as the next step instead of only reporting it (rationale § 6).

### Savings goals
- The lead figure is always the amount saved, with "Still needed" as a detail. Past the midpoint, lead with "$X to go" (rationale § 11).

### Credit cards, Shopping, Insights
- `PurchaseWorkspace` and `GoalWorkspace` keep local opacity fills; replace them with `accentWash` or `well`.
- Check each list against "tables before cards".

### Shell and settings
- Every toolbar item should also be a menu command (HIG). "Add data" is (File, ⌘N); the Overview section jumps are not, and the Navigate menu lists only the Finances destinations, not Planning.
- About 260 literal spacing values remain across the feature views (largest: `AccountViews` 33, `CashFlowView` 26,
  `BalanceMovementView` 22, `RecurringView` 22, `StatementImportView` 21). Migrate them screen by screen to `Space`.

## How to check a screen

1. `Scripts/design-check.sh` passes.
2. Look at it in light, dark and Increase Contrast, with the system accent set to something other than Multicolor.
3. Turn colour off (Accessibility → Display → Colour Filters → Greyscale): every state should still read.
4. Turn on Reduce Motion: nothing should slide.
5. VoiceOver: the lead figure, the selected item and every chart value are reachable and named.
