# How finance apps relay information

A survey of how established finance apps show balances, gains and losses, transactions, budgets and charts,
made in December 2026 to ground Stashed's interface in convention rather than theory. Sources are official
help centres, design-system code, App Store listings and screenshots, and named reviews. **[AS]** marks a detail
seen directly in current App Store screenshots, which are marketing renders.

Apps covered: Copilot Money, Monarch, YNAB, Rocket Money, Quicken Simplifi, Lunch Money, Empower, Apple Card,
Chase, Revolut, Monzo, Credit Karma (budgeting and banking); Robinhood, Coinbase, Apple Stocks, TradingView,
Fidelity, Schwab, Vanguard, Wealthfront, Betterment, Public, Yahoo Finance, Kubera, Sharesight, Delta (investing);
Quicken for Mac and Windows, Banktivity, MoneyMoney, MoneyWiz, Moneydance, Actual Budget, YNAB web, Copilot for Mac
(desktop).

## 1. Gain and loss

**Every app with evidence uses green for good and red for bad** (11 of 11 budgeting apps, every investing app
with a source). Mainland China, Japan, South Korea and Taiwan reverse it; brokers serving them (moomoo, IBKR)
let people flip it.

- **Colour is paired with a second cue**, never replaced by one: an arrow (Monarch "↑ $32,483 (4.5%) 1 month",
  Credit Karma "▲ $800 this month", Banktivity ▲/▼ beside each holding [AS]), a sign, or a pill.
- **Colour follows meaning, not direction.** Spending that rose is red (Credit Karma, Copilot's "↗ 19%" spend
  pill); rising debt is orange (Rocket Money); a rising balance is green.
- **Accessibility is an option, not a removal.** Robinhood's "Accessible colors" toggle
  ([support](https://www.robinhood.com/us/en/support/articles/accessibility-options/)), Copilot's colour-blind palette
  ([dispatch](https://www.copilot.money/dispatch/accessible-charting)), Futubull's pink-green scheme and hollow/solid candles
  ([Android story](https://developer.android.com/stories/apps/futu)), Delta's monochrome mode, and Apple, Coinbase and
  Robinhood declaring *Differentiate Without Color Alone*.
- **Shades are defined per appearance**: darker in light mode, brighter in dark. Coinbase's open design system:
  green `#098551` / red `#CF202F` light, `#27AD75` / `#F0616D` dark, with pale washes for pills
  ([CDS theme](https://github.com/coinbase/cds/blob/master/packages/web/src/themes/coinbaseTheme.ts)).
- **The brand colour stays separate** from gain and loss (Coinbase blue `#0052FF`; Robinhood's neutral UI with
  "purposeful pops of Robin Neon").

## 2. Headline figures

- **One large figure, with its change beside it**: arrow, amount, percent and a named period (Monarch, Empower
  "1 year +$18,622", Rocket Money, Credit Karma, Copilot) [AS].
- **Budget apps lead with what is left** ("Free to Spend $2,272 left", "Ready to Assign", "$1,415 Left this month",
  "$1,538.00 left for 23 days"): 6 apps. Trackers lead with net worth.
- **Whole dollars in headlines** (6 apps), cents in lists. Monzo and Revolut set pence smaller; Copilot sets the
  `$` as a small superscript [AS].
- **A comparison to a prior period** sits nearby (Copilot "vs $6,842 in Jan 1 – Sep 12", Apple Card "more or less
  than last week", Monarch vs S&P 500).
- Dashboards are mostly **rounded cards or tiles** (about 9 of 12 budgeting apps); dense tables are the exception
  (Lunch Money, YNAB web).

## 3. Transactions

- **Income in green with a "+"** (Monzo, Simplifi, Copilot, Lunch Money; 4 of 5). Revolut keeps it neutral.
- **Expenses are neutral, never red** (6 of 6); four apps show a minus sign, Monzo and Copilot leave them unsigned.
- **Row anatomy**: merchant logo or a category tile (Copilot's emoji on a pastel square), merchant, category,
  amount with cents. Future items sit on tinted rows (Monzo); estimates carry a tilde ("~$59.03", Rocket Money).
- **Desktop registers** (Quicken, Banktivity, MoneyMoney, Actual) add a running balance calculated in date order,
  a cleared/reconciled status, a live total of the selection, and a one-line/two-line density toggle. Desktop apps
  more often colour outflows red (MoneyMoney, Banktivity, Quicken Windows, Actual).

## 4. Categories

- **Each category has an identity**: a colour (about 8 apps), an emoji or icon (Copilot, Monarch, YNAB).
- **The same colour everywhere** the category appears: progress bars, charts, chips (Copilot
  [changelog](https://copilot.money/changelog), Apple Card's fixed category colours).
- Monarch's Sankey colours each flow by category group [AS].

## 5. Budgets

- **Green → amber → red** for on track, trending over, over (YNAB, Copilot, Lunch Money, Monarch, Banktivity).
  YNAB adds grey for empty ([colours guide](https://support.ynab.com/en_us/colors-and-icons-in-your-plan-HJQv_XHko.md)).
- **"Left" leads** (6 apps); Empower is the exception ("$3,815 of $5,000").
- **Pace is shown**: Copilot's dotted ideal-pace line with a four-step coloured actual line
  ([line colours](https://help.copilot.money/en/articles/10309907-dashboard-line-colors)), Banktivity's today triangle,
  Monarch's tick, Chase's "Daily pacing" ring.
- **Plain-language status** beside the bar: YNAB "Funded. Spent $572.17 of $800.00", Monarch "$399 remaining".

## 6. Charts

| Job | What most apps use |
| --- | --- |
| Net worth over time | Line with a soft area fill and range chips 1M · 3M · 6M · YTD · 1Y · ALL (Monarch, Rocket, Empower, Chase, Copilot). Desktop apps also use assets above the axis, liabilities below, net as a line (Banktivity, YNAB). |
| Cash flow | Monthly bars, positive green and negative red (6 apps). Sankey is Monarch's signature, offered beside trend bars. |
| Category breakdown | Donut or arc (Simplifi, Rocket, Empower), or a single stacked bar (Credit Karma, Lunch Money). |
| Portfolio | Line or area coloured by direction; candlesticks green/red, user-editable (Robinhood, TradingView, thinkorswim). |
| Projection | Solid to today, dotted after (Simplifi), or a dotted ideal line (Copilot). |

- **Press and hold or hover to read a value** at a point (Apple, Robinhood, Coinbase, Vanguard, Sharesight).
- **A dotted baseline** for the previous close or reference (Apple Stocks, Coinbase reference lines).
- **Soft gradient fills under lines** are common; Coinbase turns them off in dark mode and offers a dotted fill.
- TradingView's **baseline chart** colours the line teal above a reference and red below
  ([source](https://github.com/tradingview/lightweight-charts/blob/master/src/model/series/baseline-series.ts)).

## 7. Desktop conventions

- **The sidebar is a balance sheet** (both Quickens, Banktivity, MoneyMoney, MoneyWiz, Moneydance, Actual, YNAB):
  accounts grouped by type, balances right-aligned, group subtotals, a net-worth or total line. Copilot for Mac
  lists "My accounts" with balances and coloured dots [AS]. Quicken lets you choose today's, projected or online balance.
- **System sidebar and dark mode, the brand's own content colours** (Banktivity, MoneyMoney, Copilot).
- **Every chart drills down** to its transactions (Banktivity, Quicken, Monarch, Moneydance).
- Keyboard triage (Copilot: X, R, C, F), a menu-bar balance window (MoneyMoney).

## 8. What makes the best ones feel made, not generated

1. A verdict, not just a chart: Copilot's pace line that changes colour, with a "$268 under" pill.
2. Colour by meaning: spending up is red, debt up is orange, savings up is green.
3. Money typography: smaller pence (Monzo, Revolut), superscript `$` (Copilot), a dedicated numeric font (Moneydance).
4. One vocabulary of states used everywhere: YNAB's red / yellow / green / grey pills with a sentence beside each.
5. Editorial warmth: Monarch's serif headlines on cream and category-coloured Sankey.
6. Showing the future: dotted projections, "left for 23 days", tinted upcoming rows.
7. Respectful accessibility: an alternate palette and shape cues, with green and red kept as the default.

## 9. What this means for Stashed

The December design-system pass removed conventions every one of these apps relies on. Restore them, in
Stashed's own shades, and keep the accessibility as an addition. Rows marked **done** are in the app.

| Area | Before | Convention-led change |
| --- | --- | --- |
| Gain and loss | Neutral; sign and shape only | **Done.** Green and red by meaning, plus the triangle and sign. The sign and shapes stay as the second cue. |
| Overview headline | Net worth alone, change as grey text | **Done.** Net worth with "▲ $2,650 (5.8%) this month" in green, and income, spending and net cash flow as cards with their change against last month and a sparkline. |
| Transactions | Signed, all neutral | **Done.** Income green with "+", expenses neutral with "−", transfers secondary, cents. Later: running balance, cleared state, selection total. |
| Categories | No identity | **Done.** A colour and SF Symbol per category in rows, the Sankey, budgets and History. |
| Cash flow Sankey | Grey ribbons | **Done.** Ribbons in category colours, Income and Saved green, Drawdown red. |
| Balance movement | Hollow/filled grey boxes | **Done.** Green hollow rises and red filled falls. |
| History | Spending accent, income grey dashed | **Done.** Income green and solid, spending accent and dashed, surplus and deficit bands green and red. |
| Budgets | Accent bar, red only when over | **Done.** Green, amber or red by pace, a today marker, "left" leading, a status line, a per-day amount. |
| Sidebar | Navigation only | **Done.** Accounts grouped by type with balances and subtotals, net worth at the foot; an account opens its transactions. |
| Money type | Plain | Cents set smaller in headline figures; tilde for estimates. |
