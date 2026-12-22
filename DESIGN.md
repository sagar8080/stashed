# Design: Stashed

The locked system. Every screen follows it and every change to it is made here first, on purpose.
Code names a role (`.textSecondary`, `.role(.caption)`, `Space.x4`), never a literal.
Why each rule exists, with sources, is in [docs/design/rationale.md](docs/design/rationale.md).
How established finance apps show the same information, and what Stashed takes from them, is in
[docs/design/finance-app-research.md](docs/design/finance-app-research.md). Conventions people already read
fluently win over theory: change one only with evidence that the replacement reads better.
Where the app still diverges is tracked in [docs/design/audit.md](docs/design/audit.md).

## Every window

Use the same cool canvas, white cards, one lead panel in the area's colour, petrol selection, type scale and spacing in Pulse, detailed tools, setup, settings and Ask. Lead with the purpose of the screen. Keep the next action close to the answer. Let headers wrap their controls below the title on smaller windows. Use native controls for forms and menus. Respect Increase Contrast and make disabled actions visibly different.

Explain sharing in ordinary language. Show the reviewed question, recipient, context and local alternative before sending. Keep saved answers readable without exposing model instructions, serialized requests or diagnostic codes. Make a copy of the prepared details available only on explicit request. A saved failure describes a past attempt. Every waiting state needs a way out.

## Areas and screens

Eight areas, always in this order in the sidebar. An area with several screens shows them as tabs at the top of the window, and opens on the first.

| Area | Screens | Shortcut |
| --- | --- | --- |
| Home | Home, Overview | ⌘1 |
| Activity | Transactions, Review, Categories | ⌘2 |
| Spending | Spending, Cash flow, Insights, Patterns, History | ⌘6 |
| Plan | Budgets, Goals, Subscriptions, Recurring, Opportunities | ⌘3 |
| Cards | Cards | ⌘7 |
| Accounts | Accounts | ⌘8 |
| Investments | Investments | ⌘9 |
| Ask Stashed | Ask Stashed | ⌘5, ⌘K |

Recurring keeps ⌘4. The numbers follow the shortcuts people already use, not the sidebar order. Put a new screen inside an area; don't add a ninth. Two screens that answer the same question become one. Every screen stays in the searchable All screens panel. Statements waiting for a decision show as Imports under Activity, and Activity carries the number of items to review. Use small monochrome symbols, one selected row and a single footer for workspace and appearance controls.

**Home** answers four questions in this order: what is safe to spend, what needs attention, what is due, and what I am worth. Overview opens All time.

**Cards** leads with which card to use for what. Reminders appear only when a limit is nearly used, a quarter needs activating or a fee is due. Judge a fee by what the card earns beyond the next-best card held, and only with a full year of records. **Credits** is a checklist: one click marks a credit used, a popover marks part of it. Count a statement credit only when it names the credit, and offer the rest. A mark and a statement credit for the same period are the same money.

**Subscriptions** answers what each service costs and what rose. **Recurring** answers what is due and when. Neither repeats the other. Say that Stashed doesn't cancel anything; it only watches for a later charge.

**Property** on Accounts holds only what the person entered. Draw each value flat until the next one, never sloped between them, and show the date of a balance owed. It opens in place, since it has no transactions.

## Dashboards and Ask

Use [the Insights prototype](Design/Mockups/stashed-insights.html) as the visual reference for Insights, Spending, Cash flow, Investments, Opportunities and Ask Stashed. These screens use the adaptive surfaces, typography and chart colors in `App/DesignSystem/PulseStyle.swift`.

- Default to all available net worth history. Break the line at missing months and distinguish estimates from reported balances.
- Default monthly trends to full calendar months and the current month to date. Offer a separate same-day comparison. Keep the gauge, selection and entry list on the same dates. Leave missing periods blank. Show a rolling average only with three covered, comparable periods. Keep refunds in category changes.
- Let people inspect the underlying ledger or continue in Ask. A suggested question stays editable until the person sends it. On wide screens supporting charts sit beside the answer. On narrow screens keep them in the conversation.
- Show a change asked for in Ask on one card: the merchant, limit or goal, the old value quiet and the new one large, how many transactions move, then Approve and Decline. Approved, undone and declined replace the buttons in place. An unclear request gets one short question with answers to pick, never a form.
- Keep hypothetical contributions separate from recorded balances. Show the rate, time horizon and contribution assumptions alongside projections. Scenario controls never move money.
- Use an illustration only where there is no content yet. Once there is, the content takes its place. Amounts, account labels, merchants and charts come from the active workspace. Clear temporary choices on lock and workspace changes.

## System

- **Idea.** A ledger you can read at a glance: the answer first, the reason beside it, the record one click away.
- **Look.** Calm white, one deep note. A cool, very light canvas, white cards, and one rich petrol panel per
  screen that holds the figure the screen is about, set large, with its own chart. Petrol is also the accent,
  used the way a pen is used: for what you are looking at and what you can do. Money speaks in the
  colours every finance app uses, green for gain and red for loss, in Stashed's own forest and rust shades,
  and each spending category keeps one colour and one symbol everywhere it appears.
- **Platform.** A native macOS 27 app. System sidebar, toolbar, controls, menus and materials; the identity
  lives in the content layer (colour roles, type, figures, charts), never in custom chrome.
- **Genre.** Modern-minimal, app screens. Lead with the pattern. Keep exact amounts and the rows behind them available on selection.

## Colour

`App/DesignSystem/Palette.swift` holds the source values in OKLCH, neutral hue 250 and accent hue 224. Every role resolves per
appearance: light, dark, and both Increase Contrast variants. Dark is re-derived from the same hues, not inverted.
`Scripts/design-check.sh` fails the build if any promised pairing drops below its WCAG minimum.

| Role | Job | Light | Dark |
| --- | --- | --- | --- |
| `canvas` | The reading surface | `#FBFCFE` | `#15171A` |
| `well` | A quiet fill that groups without a border | `#EFF3F6` | `#202327` |
| `text` | Body text and figures | `#1A1F24` | `#E8EBEF` |
| `textSecondary` | Labels, captions, supporting text | `#5B6168` | `#ACB2B7` |
| `textTertiary` | Placeholder and disabled only; never carries information alone | `#888D92` | `#767B80` |
| `rule` | Hairlines between rows (decorative, below 3:1 on purpose) | `#DDE0E3` | `#303337` |
| `ruleStrong` | Edges that carry meaning: a zero line, a selection marker | `#82878C` | `#7C8186` |
| `accent` | The selection, links, the primary action, the spending series | `#006784` | `#66C9EC` |
| `accentWash` | Behind selected content | `#DEF0F8` | `#203137` |
| `gain` | Money in, and any move in the good direction | `#007E46` | `#61DA92` |
| `gainWash` | Behind a gain: a surplus band, a rising candle's body | `#E1F7E7` | `#173221` |
| `loss` | Any move in the bad direction | `#C5312E` | `#F38275` |
| `lossWash` | Behind a loss: a deficit band | `#FFEBE7` | `#3F221E` |
| `caution` | A budget ahead of its pace: at this rate it ends over. Always with words and a symbol | `#985C00` | `#E9B452` |
| `attention` | Needs action now. Always with words or a symbol | `#AE4022` | `#EC9979` |
| `attentionWash` | Behind a message about it | `#FDECE7` | `#3D241D` |
| `positive` | Done or settled. Always with words or a symbol | `#2A7257` | `#7ECAA9` |
| `dataNeutral` | Chart marks that are data but carry no direction or category | `#81878D` | `#81878D` |
| `dataContext` | Reference marks behind the data: last month, a range, a target | `#CDD1D6` | `#3E4348` |

Category colours are ten hues at one lightness (`Palette.CategoryHue`), each at least 3:1 on `canvas` and `well`
in every appearance: Housing blue `#008BDD`, Groceries teal `#009996`, Dining orange `#CC6200`, Shopping magenta
`#C5579A`, Transport amber `#B07A00`, Subscriptions violet `#9B67D1`, Utilities sky `#0095B8`, Health olive
`#7E8E29`, Travel brown `#B1735D`, and slate `#7D8594` for Other and transfers (light values; dark, high-contrast
and the rest are in `Scripts/design-check.sh --table`). Any other category name gets a stable hue from its letters.

The window itself uses `PS.canvas` (`#F3F5F7`, `#0F1215`) behind `PS.panel` cards (`#FFFFFF`, `#191D21`).
Each area has its own lead colour (`Area.lead`), the same in every appearance: moss for Plan, plum for Cards, ink for
Accounts, dusk for Investments, and petrol for Home, Activity, Spending and Ask. Only the lead panel takes it; selection, buttons and links stay petrol.
Its content always takes the dark roles, and `design-check.sh` checks `Palette.leadPromises` against every lead colour.
Lines on it use `PS.leadRule`.

Rules:

1. **Green is gain, red is loss**, as in every finance app people already use. `Color.change(_:risingIsGood:)` picks
   the colour from what the move means, not which way it went: income up, savings up and net worth up are `gain`;
   spending up and debt up are `loss`. Zero is `textSecondary`.
2. **Colour is never the only cue.** Every coloured amount also carries a sign (`+`, `−`), a triangle (▲ ▼), a word
   ("more", "less", "over limit") or a shape (hollow or filled, solid or dashed). Someone who cannot tell the two
   colours apart, or who has Differentiate Without Color on, loses nothing.
3. **Money in is green, money out is neutral.** In a ledger, income and refunds are `gain` with their `+`; expenses
   stay `text` with their `−`, never red; transfers between your own accounts are `textSecondary`
   (`Color.amount(_:category:)`).
4. **A change sits beside the figure it changes**, in its colour: `ChangeLabel` writes "▲ $2,650 (5.8%) this month".
5. **Each category has one colour and one SF Symbol** (`CategoryStyle`, `CategoryIcon`, `CategoryLabel`), used in
   ledger rows, cash-flow ribbons, budget rows and the History comparison alike.
6. **One accent**, for the current selection, links, the primary action and the spending series. Selection never
   recolours a gain or a loss; it adds `accentWash` behind, a heavier stroke or a semibold label.
7. **`attention` means act now** (a budget over its limit, an import error), with words. It is not the colour of
   a falling number; `loss` is.
8. **`positive` marks a settled state** (a key verified, a goal reached), with words or a symbol.
9. Native controls take the **user's accent colour**. The `AccentColor` asset makes it Stashed ink when the user's
   setting is Multicolor. Content (charts, links, selected rows the app draws) always uses `accent`.

## Scenes

`App/DesignSystem/Scenery.swift` draws five original landscapes as vectors, so they are sharp at any size and add nothing
to the download. Each belongs to one part of the app and appears nowhere else:

| Scene | Place | Used for |
| --- | --- | --- |
| `lake` | A balloon over a lake at dusk | Goals. The balloon's height is the share saved |
| `terraces` | Terraced fields in the morning | Budgets |
| `harbour` | A lighthouse at night | The first account and the locked workspace |
| `road` | A coast road at sunset | Cards |
| `summit` | A ridge above the clouds | Investments |

- A scene fills a place with no data in it: an empty screen, a sheet's heading, a goal's picture, or **Worth a look** on Home.
  Never put one behind a chart, a table or a figure someone compares. Lead panels take the quiet `Ridge` instead.
- Words go on the left of a `SceneryPanel`, whose scrim keeps them at 4.5:1 or better. The one action is a `SceneryAction`.
  Words at the foot of a scene set `wordsLow`, which darkens the ground under them too.
- **A moment** (`MomentPanel`) is a scene with what was finished: a goal reached, a month under budget, a debt paid off.
  It appears once, below Home's lead panel, only for something that happened since the last look, and closes for good.
- Layers follow the pointer by a few points, nearer ones further. Nothing loops, and Reduce Motion turns it off.
- Paint is written in `Scenery.swift` and used only there. Scenes are hidden from VoiceOver; the words beside them carry the meaning.

## Type

SF Pro throughout, two weights (regular and semibold), six sizes on a 1.2 ratio from the macOS body size of 13 pt, and one display size.
`MoneyFigure` sets the cents of a large amount smaller, so it reads at a glance and stays exact.
Numeric roles use tabular digits so columns align.

| Role | Size | Weight | Use |
| --- | --- | --- | --- |
| `caption` | 11 | regular | Labels, column heads, axis text, metadata |
| `body` | 13 | regular | Running text, table cells, controls |
| `bodyStrong` | 13 | semibold | The name that identifies a row |
| `amount` / `amountStrong` | 13 | regular / semibold | Money inside text or a table; a total |
| `heading` | 16 | semibold | A section inside a screen, a sheet title |
| `figure` | 19 | semibold | A supporting figure |
| `title` | 22 | semibold | The screen's name |
| `figureLead` | 32 | semibold | The one figure the screen is about, when it has no lead panel |
| `display` | 50 | semibold | The figure on a lead panel, and the amount being typed in a sheet |
| `code` | 16 mono | regular | Text copied character by character (a recovery key) |

Labels are sentence case and never tracked or set in capitals. No size below 11 pt. macOS has no Dynamic Type,
so sizes are fixed and the system text-size setting governs only the sidebar.

## Space, radius, layout

- **Space** is a 4 pt grid: `Space.x1` 4, `x2` 8, `x3` 12, `x4` 16, `x5` 20, `x6` 24, `x8` 32, `x10` 40, `x12` 48.
- **Radius**, one per nesting level: `Radius.inner` 4 (marks inside content), `element` 8 (wells, fields), `container` 12 (sheets the app draws).
- **Layout.** Content is capped at `Metrics.contentWidth` (1480 pt) with `Metrics.screenInset` (32 pt) margins; wider windows add margin, not line length. Cards are `PS.gap` (20 pt) apart; inside a card, sections are separated by space or a `Rule`, not by more boxes.
- **Targets.** Icon-only controls are at least `Metrics.minimumTarget` (28 pt). Whole rows are the target, never just the chevron.

## Structure

- **One lead panel per screen** (`leadSurface()`), at the top, only where one figure or answer is the point: Home, Overview,
  Accounts, Budgets, Goals and Cards. Everything else is a white card (`reportSurface()`, `pulseCard()`).
- **One lead figure per screen** (`lead: true`), with up to three supporting figures beside it. A dashboard
  opens with them as `StatCard`s: the lead card wider, each card with its change against the prior period
  (`ChangeLabel`) and its recent trend (`Sparkline`), as most finance dashboards do. Lists of records are never cards.
- **Two views of one subject share a card.** `PulsePair` puts them side by side with a hairline between, or stacked when
  the window is narrow. A chart and the rows that explain it are one card, not two.
- **Tables before cards.** Records are rows in a `Table` or a list separated by `Rule`. A `Panel` (well fill, no border, no shadow) is for a self-contained widget or an inspector, and never sits inside another panel.
- **One level of disclosure.** Row → inspector or ledger. Deeper detail opens a sheet, not a third column.
- **Four states per region.** Every region that loads data defines loading, empty (`EmptyMessage` with the one action that fills it), error (words in `attention` with what to do) and filled.
- **Budgets lead with what is left** ("$247 left", "$688 left for 17 days"); spent is the supporting line.
  A category's meter keeps its category colour on track and turns `caution` ahead of pace and `attention` over, with a today
  marker where spending would be at an even pace, and a `BudgetStatusLabel` in words and a symbol beside it.
  A running month compares with the same days of the month before ("vs Oct 1–14"), never with a whole month;
  on its last day it compares with the whole month before.
  A budget is always judged by its month's room: the limit plus what was carried in (`BudgetStanding.room`). Say "carried in"
  wherever the two differ, and never judge by the limit alone.
- **Change it where you see it.** A limit is dragged on its own chart, a goal's finish date on its projection. Beside every
  handle (`ChartKnob`) an `AmountStepper` takes the exact amount by keyboard, and Undo puts the old one back. Sheets
  are for creating and deleting; they lead with the amount, set large, and say what it comes to as it is typed.
- **Subtitles** only where the title does not already say what the screen is for.
- **Explanations wait behind an `InfoSign`**: how a figure was worked out, what it leaves out, how to read a chart. A page carries facts, in a few words. Warnings, errors, estimates marked `~`, and anything about consent, security or deleting stay in view.
- **Sidebar** lists the eight areas. Show Imports only when statements wait for a decision. Expanding Accounts reveals exact
  balances in the selected currency, grouped by type. Selecting an account opens its transactions.
  Debt keeps its minus sign and stays neutral. Keep the searchable All screens button above the footer.
- **Toolbar** has at most three groups with one primary action on the trailing side.

## Money

Implemented in `App/DesignSystem/Money.swift`. Always format through `money`, `signedMoney` or `signedPercent`.

- **Every amount is exact.** Cents are written whenever there are any: `$1,412.97`. A whole amount drops the `.00`: `$3,850`. Nothing is rounded to whole units, so parts beside a total always add up to it. Records (a transaction, a balance, a statement line) always show cents. Only axis ticks compress (`$48K`).
- **The true minus sign** (U+2212) for negatives: it is as wide as a digit and the plus sign, so signed columns align, and VoiceOver reads "minus".
- **A change is always signed** (`+$2,650`, `−$751`, `+5.8%`), or led by a triangle in `ChangeLabel`. An amount
  that is not a change has no plus sign.
- **Ledger amounts are signed**: `+` is money in and green, `−` is money out and neutral.
- **An estimate carries a tilde** (`~$649`), so it never reads as a recorded amount.

## Data visualisation

- **Colour by meaning.** Income and surplus in `gain`, deficits and falls in `loss`, spending in `accent`, each
  category in its own colour; marks with no direction or category in `dataNeutral`; reference marks in `dataContext`.
- **Balance movement:** a month that rose is a hollow `gain` candle on `gainWash`, one that fell is a filled `loss`
  candle, with its signed change above. The selected month gets `accentWash` behind it.
- **Cash flow** uses category colours for spending ribbons. Income, Net credits and Net inflow use `gain`, Net outflow and Reversals use `loss`, and Net transfers uses `accent`. Rank categories by net cost and label a collapsed group by its count. Keep thickness proportional even for small amounts.
- **Sparklines** carry no axis: a line with a flat 10% fill, a dot on the latest month, gaps for months with no
  data, and a dotted zero line for a figure that can go negative. Income is `gain`, spending `accent`, and a
  figure with a direction (net worth, net cash flow) takes the colour of its latest move.
- **Spending pace** (`PaceChart`): this month's cumulative spending as a solid line with a faint fill, last month's dashed in
  `dataNeutral`, a budget's limit as a labelled dotted rule. Past the limit the line turns `attention`.
- **Budgets at a glance** (`BudgetRing`): the ring fills with what is spent, in the category's colour around its symbol, with a
  today marker. Over, the ring closes, a second arc runs around the outside and the symbol becomes an exclamation mark. What
  is left is written out below. Bars stay wherever budgets are compared exactly.
- **What was carried in:** a column a month, left over above the line in `gain`, overspent below in `attention`. The columns add
  up to what was carried in, and a month not on record is a dash.
- **Simulated futures:** the plan's own single line stays, and a band behind it covers the middle 8 in 10 futures. The
  share that works out is written with `~` and "of simulated futures", and reads "less than 1%" or "more than 99%" unless
  it is certain. Every assumption is on the same screen and can be changed there. Never "you will".
- **Shares of a whole** (`ShareBar`): one bar split into parts, each named beneath with its amount and share. Categories take
  their own colours; series that are not categories, such as accounts, take `Color.series`. Use a pie or donut for a small set of positive shares with the total and exact values in an adjacent key.
- **Trends and distributions.** Use bars for monthly amounts, a line for a rolling average, and labelled points for frequency and ticket size. Keep gaps in time series. Give single observations a composition view.
- **Balance history.** Distinguish estimated points from bank reports in the chart and the selected amount. Estimates never become stored evidence.
- **Small multiples** (`TrendTile`): one category per tile, a bar a month with the latest at full strength and the usual
  level ruled across. More than usual is `attention`, less is `gain`.
- **Ranked amounts** (`RankBars`) and **days of the week** (`WeekdayColumns`): bars from zero on one shared baseline, the
  amount written at the end of each.
- **A month by day** (`SpendHeatmap`): a calendar whose cells deepen in `accent` with the day's spending; days to come are outlined.
- **Against usual** (`DivergingBars`): changes either side of a centre line, more to the right in `attention`, less to the left in `gain`.
  `basis` names what it compares with ("Less than September"), unless that is the usual month.
- **Income to what is left** (`WaterfallChart`): income in `gain`, each category hanging from where the last ended, the remainder in `gain` or `loss`.
- **In and out** (`InOutColumns`): income outlined, spending filled, the remainder written above each pair.
- **What is due** (`DueTimeline`): stems along a line of dates, pay above in `gain`, bills below in `accent`, taller for larger.
- **Insight lives where the person already is.** Today carries the month's charts and findings; other screens draw their own subject. No finding is only reachable from the Insights screen.
- **Position before length before area.** Aligned bars and lines on a shared baseline; bars start at zero; one y-axis.
- **No shadows or 3D in marks.** The area under a line fades from its own colour to nothing (`Color.fade`); no other gradient. Bars are solid, with the current period at full strength and earlier ones lighter where one period is selected.
- **A second cue besides colour** for every series a chart distinguishes: line style (income solid, spending
  dashed), point shape (circle, diamond), fill (hollow, filled), or a label in words.
- **The pointer reads the chart** (`.chartReadout(_:)`): the nearest month or day, its exact figures and a dot on each line. Reading never changes a selection; that takes a click.
- **The title or caption states the message** ("For every $100 earned, about $41 remained"), and every chart has a key in words.
- Charts are hidden from VoiceOver as images and expose each month or point as a labelled, focusable element instead.
- A mark that speaks says the same exact amount as the readout, never the raw number. A drawing read as one element takes `.isImage`. A row that opens something stays a button: never put `.accessibilityElement(children: .ignore)` on a `Button`, which drops its role and its press.
- A `TextField` title is only a placeholder outside a form, so it also gets `.accessibilityLabel`.

## Accuracy

Every figure on screen is exact or says that it is not.

- **Headlines reconcile across screens.** Net income includes reversals. Net spending includes excess refunds. The cash-flow diagram shows those offsets separately to keep band widths positive. Net cash flow plus net transfers equals net posted activity. Only reported balances establish net worth. Missing activity is a gap, while an observed net zero is a zero.
- **Show the basis for a decision.** Today leads with the selected account, the date of its balance, the amount reserved and the window before payday. The forecast lets someone inspect individual days. Review and upcoming payments stay ahead of longer-term analysis.
- **Keep the evidence in scope.** A calendar day opens that day in the ledger. A group budget opens the purchases and credits it covers. Filters are visible, removable and operable with the keyboard.
- **Make changes explicit.** Before moving a budget limit, show both new limits, keep the combined amount unchanged and say which months the change affects.
- **A labelled data point is the figure itself.** Bars, steps and cells are labelled with `money(_:_:)`, never an abbreviation such as "$4K". Only an axis tick may be abbreviated (`axisMoney`).
- **An estimate carries `~` and says what it rests on.** Nothing is projected by a straight line from part of a month.
- **Compare like with like.** A month that is not over is compared with earlier months through the same day, and is marked "so far" beside full months. A month the ledger does not cover is left out of an average, never counted as zero.
- **Parts add up to the whole.** A chart's parts sum to the headline beside it; percentages in a legend sum to 100 (`Shares.wholePercents`). `DataQualityTests` reconciles each chart's inputs to the month's total.
- **A length is never negative.** A group that nets to zero or less is left out of a bar chart, and the caption says so; the table lists it.
- **Name the period.** A legend names the months it draws, not "this month" and "last month".
- **Moving money between your own accounts is not spending**, whatever a bank calls the category.

## Motion

- Motion shows a change of state or where something came from; nothing loops. A chart is drawn in and a main figure rolls up once, when it is first seen.
- `MotionKind.state` (150 ms ease-out): hover, press, selection. `MotionKind.disclosure` (250 ms): expanding. `MotionKind.value` (350 ms, snappy): a figure or a mark moving to a new value when the month or the data changes. `MotionKind.arrive` (800 ms, smooth): a chart drawn in or a figure rolling up, once.
- Navigation takes effect immediately. Every chart arrives: columns rise one after another (`.risesIn(columns:)`), lines and flows run in from the left (`.wipesIn()`), rings are drawn around (`.sweepsIn()`), a single bar grows from its baseline (`.growsIn(from:)`). Add `.motion(.value, value:)` so the marks move when the data does.
- `MoneyFigure` and `PulseFigure` roll their digits (`RollingFigure`) on arrival and on every change. VoiceOver and tests read the real amount from the start.
- Anything clickable answers the pointer: `.buttonStyle(.row)` for a row or card (a wash on hover, deeper when pressed), `.buttonStyle(.pressable)` for a link or icon. `.plain` is not used; `Scripts/design-check.sh` refuses it, and refuses spacing or padding written as a number instead of `Space`.
- Always through these or `.motion(_:value:)` / `withMotion(_:reduceMotion:_:)`; all land at once under Reduce Motion.

## One frame for every screen

- Every screen starts with `ScreenHeader` (name, one line without a full stop, controls on the right), inside `Metrics.screenInset` and capped at `Metrics.contentWidth`.
- Use `PeriodControl` for months, and for "All time" where a screen offers it. In a balance history, navigate only among dates with usable readings.
- Sheets are 654 pt wide and never change width while open.

## Shared components

One way to show each of these. Use the component, never a local version.

| Component | Shows | Rules |
| --- | --- | --- |
| `AccountLabel` | An account: type symbol, name, bank, last four digits | In every row that names an account. Pickers and menus, which hold only text, use `AppState.label(for:)`, which has the same parts in the same order |
| `EmptyMessage` | What belongs here, what is missing and the one action that fills it | Add a preview from the person's own records where there are any. Never sample figures |
| `CoverageNote` | Which accounts and dates a figure includes, and what is left out | Beside any total that covers less than everything. Names the accounts left out |
| `PeriodControl` | The month a screen shows, with All time where offered | On the right of `ScreenHeader`. Shared by every screen that follows the selected month |
| `Choice`, `PulseTabs` | Two to five views of the same thing, all in sight | The only control for it; `design-check.sh` refuses a segmented `Picker`. Longer lists are a menu |
| `MerchantMark` | A merchant: its initials in the category's colour, with the category's symbol | In lists of merchants. Never a logo, and nothing is looked up online |
| `MonthInReview` | A finished month in five cards: in and out, where it went, what moved, who was paid, where it left you | Only for a month that is over. One figure and one chart a card, turned with the arrow keys |
| `AttentionRow` | One item: who it is, a word for its kind, the reason in a few words, the amount and what to do | The full explanation is in its `InfoSign`. A symbol joins the word when it is urgent |
| `AlertChoices` | Dismiss, and a menu to be reminded later or stop alerts like it | On every alert, wherever it is shown. Each choice can be undone |
| `DecisionToast` | What was just decided, with Undo | At the foot of the window for seven seconds, longer under the pointer. Review also keeps an Undo for its last decision |
| `InfoSign` | An explanation, on hover or a click | `SectionHeader(info:)`, `PulseHeading(info:)` and `PulseNote(info:)` place it |
| `LimitTrack` | A limit set against the person's own figures | Bars show how many fall at each point; the ones the limit catches are `accent`. Say beneath it how often it would have fired |
| `StatCard` | One figure with one change line and an optional trend | Every card in a row has the same height and lines up, with or without a change or trend |
| `AmountStepper` | One amount changed in place | Saves on Return, on a nudge or when the field loses focus. An invalid amount goes back to the saved one |
| `BudgetRingTile` | One budget's ring, its name and what is left | In a row of its kind on Budgets and Home. VoiceOver reads it as one sentence |
| `AssumptionSlider` | One assumption a projection rests on: name, value, slider | Beside the projection, which follows the drag. Arrow keys move it one step |
| `QuietButton`, `PulseAction`, `TextLink` | The three buttons | Quiet is the window's default. One `PulseAction(primary: true)` per region. `TextLink` for going somewhere |
| `CardArt` | A payment card, drawn, in one colour for each issuer | Beside the card's name. Never a logo or a copy of a real card |
| `SceneryView`, `SceneryPanel` | A place, alone or with words on it | See Scenes. `EmptyMessage(scene:)` for the first screen of an area |
| `ReviewDeck` | One waiting decision, large, with the queue beside it | Return approves and every other action shows its key. The reason comes before the choice. The list is one press away |
| `CategoryFinder` | A category, by a few letters or one press | Offers the likely ones before anything is typed. A new name is never marked on its own |
| `SplitEditor` | One transaction divided along a bar | The last part takes what is left, so a split always adds up |
| `BulkBar` | What can be done to the selected entries | Says how many change and what stays before anything is saved. One Undo for all of it |
| `TagChip`, `TagTotals` | The person's own labels | Money in and out stay apart, one line for each currency |
| `TransactionInspector` | One transaction | Always in this order: name, facts, category, split, tags, note, transfer, refund, receipt, corrections, privacy |

## The Floor, for SwiftUI

Not waivable. `Scripts/design-check.sh` enforces the mechanical ones outside `App/DesignSystem`.

1. No literal colours: no `Color(red:…)`, `Color(hue:…)`, `.white`, `.black`, `.red`, `.green` etc. Name a role.
2. No literal fonts: no `.system(size:)`, no `.font(.caption)` text styles. Use `.role(_)`.
3. No `.tracking`, no `.textCase(.uppercase)`, no tracked or capitalised labels.
4. No gradients in feature code. They live in the design system: the lead panel, the fade under a line, and the scenes.
5. No middle-dot strings, no arrows glued to link text, no decorative dots. Join metadata with commas or put it in columns.
6. No card inside a card, no Liquid Glass in the content layer. A card has one recipe, `cardSurface()`: a hairline and a soft lift.
7. Every interactive element is reachable by keyboard and has an accessibility label; selected state is exposed with `.isSelected`.
8. Every animation goes through the motion tokens and respects Reduce Motion.
9. No invented figures. Sample data is labelled as sample.

## Exports

The tokens live in `App/DesignSystem/` (`Palette.swift`, `Tokens.swift`, `Money.swift`, `Components.swift`, `SharedComponents.swift`).
`Scripts/design-check.sh --table` prints every role's resolved hex value per appearance and every contrast ratio.
