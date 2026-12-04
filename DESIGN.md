# Design: Stashed

The locked system. Every screen follows it and every change to it is made here first, on purpose.
Code names a role (`.textSecondary`, `.role(.caption)`, `Space.x4`), never a literal.
Why each rule exists, with sources, is in [docs/design/rationale.md](docs/design/rationale.md).
How established finance apps show the same information, and what Stashed takes from them, is in
[docs/design/finance-app-research.md](docs/design/finance-app-research.md). Conventions people already read
fluently win over theory: change one only with evidence that the replacement reads better.
Where the app still diverges is tracked in [docs/design/audit.md](docs/design/audit.md).

## System

- **Idea.** A ledger you can read at a glance: the answer first, the reason beside it, the record one click away.
- **Look.** Paper and ink. A cool near-white canvas, greys that lean toward the ink, and one ink-blue
  accent used the way a pen is used: for what you are looking at and what you can do. Money speaks in the
  colours every finance app uses, green for gain and red for loss, in Stashed's own forest and rust shades,
  and each spending category keeps one colour and one symbol everywhere it appears.
- **Platform.** A native macOS 27 app. System sidebar, toolbar, controls, menus and materials; the identity
  lives in the content layer (colour roles, type, figures, charts), never in custom chrome.
- **Genre.** Modern-minimal, app screens. Dense data renders as rows and tables, not cards.

## Colour

`App/DesignSystem/Palette.swift` holds the source values in OKLCH, ink hue 272. Every role resolves per
appearance: light, dark, and both Increase Contrast variants. Dark is re-derived from the same hues, not inverted.
`Scripts/design-check.sh` fails the build if any promised pairing drops below its WCAG minimum.

| Role | Job | Light | Dark |
| --- | --- | --- | --- |
| `canvas` | The reading surface | `#FCFCFE` | `#16171A` |
| `well` | A quiet fill that groups without a border | `#F1F2F7` | `#212327` |
| `text` | Body text and figures | `#1C1E24` | `#EAEBEF` |
| `textSecondary` | Labels, captions, supporting text | `#5D6069` | `#AFB1B8` |
| `textTertiary` | Placeholder and disabled only; never carries information alone | `#8A8C92` | `#787A80` |
| `rule` | Hairlines between rows (decorative, below 3:1 on purpose) | `#DEDFE4` | `#313337` |
| `ruleStrong` | Edges that carry meaning: a zero line, a selection marker | `#84868C` | `#7E8086` |
| `accent` | The selection, links, the primary action, the spending series | `#4253A3` | `#9CAEEE` |
| `accentWash` | Behind selected content | `#E7ECFC` | `#272D42` |
| `gain` | Money in, and any move in the good direction | `#247448` | `#68CD8F` |
| `gainWash` | Behind a gain: a surplus band, a rising candle's body | `#E1F7E7` | `#173221` |
| `loss` | Any move in the bad direction | `#B63C2E` | `#F38275` |
| `lossWash` | Behind a loss: a deficit band | `#FFEBE7` | `#3F221E` |
| `caution` | A budget ahead of its pace: at this rate it ends over. Always with words and a symbol | `#985C00` | `#E9B452` |
| `attention` | Needs action now. Always with words or a symbol | `#AE4022` | `#EC9979` |
| `attentionWash` | Behind a message about it | `#FDECE7` | `#3D241D` |
| `positive` | Done or settled. Always with words or a symbol | `#2A7257` | `#7ECAA9` |
| `dataNeutral` | Chart marks that are data but carry no direction or category | `#83868E` | `#83868E` |
| `dataContext` | Reference marks behind the data: last month, a range, a target | `#CFD1D6` | `#404248` |

Category colours are ten hues at one lightness (`Palette.CategoryHue`), each at least 3:1 on `canvas` and `well`
in every appearance: Housing blue `#2686CB`, Groceries teal `#009490`, Dining orange `#BD6526`, Shopping magenta
`#B75C92`, Transport amber `#A57800`, Subscriptions violet `#9369C0`, Utilities sky `#158EAB`, Health olive
`#7B893A`, Travel brown `#A7715E`, and slate `#798090` for Other and transfers (light values; dark, high-contrast
and the rest are in `Scripts/design-check.sh --table`). Any other category name gets a stable hue from its letters.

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

## Type

SF Pro throughout, two weights (regular and semibold), six sizes on a 1.2 ratio from the macOS body size of 13 pt.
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
| `figureLead` | 32 | semibold | The one figure the screen is about; at most one per screen |
| `code` | 16 mono | regular | Text copied character by character (a recovery key) |

Labels are sentence case and never tracked or set in capitals. No size below 11 pt. macOS has no Dynamic Type,
so sizes are fixed and the system text-size setting governs only the sidebar.

## Space, radius, layout

- **Space** is a 4 pt grid: `Space.x1` 4, `x2` 8, `x3` 12, `x4` 16, `x5` 20, `x6` 24, `x8` 32, `x10` 40, `x12` 48.
- **Radius**, one per nesting level: `Radius.inner` 4 (marks inside content), `element` 8 (wells, fields), `container` 12 (sheets the app draws).
- **Layout.** Content is capped at `Metrics.contentWidth` (1240 pt) with `Metrics.screenInset` (32 pt) margins; wider windows add margin, not line length. Sections are `Metrics.sectionGap` (40 pt) apart and separated by space or a `Rule`, not by boxes.
- **Targets.** Icon-only controls are at least `Metrics.minimumTarget` (28 pt). Whole rows are the target, never just the chevron.

## Structure

- **One lead figure per screen** (`lead: true`), with up to three supporting figures beside it. A dashboard
  opens with them as `StatCard`s: the lead card wider, each card with its change against the prior period
  (`ChangeLabel`) and its recent trend (`Sparkline`), as most finance dashboards do. Lists of records are never cards.
- **Tables before cards.** Records are rows in a `Table` or a list separated by `Rule`. A `Panel` (well fill, no border, no shadow) is for a self-contained widget or an inspector, and never sits inside another panel.
- **One level of disclosure.** Row → inspector or ledger. Deeper detail opens a sheet, not a third column.
- **Four states per region.** Every region that loads data defines loading, empty (`EmptyMessage` with the one action that fills it), error (words in `attention` with what to do) and filled.
- **Budgets lead with what is left** ("$247 left", "$688 left for 17 days"); spent is the supporting line.
  Each meter takes its status colour, `gain` on track, `caution` ahead of pace, `attention` over, with a today
  marker where spending would be at an even pace, and a `BudgetStatusLabel` in words and a symbol beside it.
  A running month compares with the same days of the month before ("vs Oct 1–14"), never with a whole month;
  on its last day it compares with the whole month before.
- **Sidebar:** the system source list. Screens first, in two groups (Finances, Planning); then the accounts as a
  balance sheet, one section per type (Cash, Credit cards, Investments, Loans, Other accounts) with its subtotal
  in the header and each account's latest balance in whole units; net worth at the foot, above Settings.
  Selecting an account opens its transactions. Debt keeps its minus sign and stays neutral. **Toolbar:** at most three groups, one primary action on the trailing side.

## Money

Implemented in `App/DesignSystem/Money.swift`. Always format through `money`, `signedMoney` or `signedPercent`.

- **Records show cents, summaries do not.** A transaction, a balance, a statement line: `$1,412.97`. A month's spending, a budget, a figure, a chart label: `$3,850`. Axes compress further (`$48K`).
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
- **Cash flow:** ribbons flow in category colours; Income, Refunds and Saved are `gain`, Drawdown is `loss`.
- **Sparklines** carry no axis: a line with a flat 10% fill, a dot on the latest month, gaps for months with no
  data, and a dotted zero line for a figure that can go negative. Income is `gain`, spending `accent`, and a
  figure with a direction (net worth, net cash flow) takes the colour of its latest move.
- **Position before length before area.** Aligned bars and lines on a shared baseline; bars start at zero; one y-axis.
- **No gradients, shadows or 3D in marks.** Translucency only where marks overlap.
- **A second cue besides colour** for every series a chart distinguishes: line style (income solid, spending
  dashed), point shape (circle, diamond), fill (hollow, filled), or a label in words.
- **The title or caption states the message** ("For every $100 earned, about $41 remained"), and every chart has a key in words.
- Charts are hidden from VoiceOver as images and expose each month or point as a labelled, focusable element instead.

## Motion

- Motion shows a change of state; nothing moves for decoration. No count-up numbers, no load-in animation.
- `MotionKind.state` (150 ms ease-out) for selection and hover; `MotionKind.disclosure` (250 ms ease-in-out) for expanding.
- Always through `.motion(_:value:)` or `withMotion(_:reduceMotion:_:)`, which land at once under Reduce Motion.

## The Floor, for SwiftUI

Not waivable. `Scripts/design-check.sh` enforces the mechanical ones outside `App/DesignSystem`.

1. No literal colours: no `Color(red:…)`, `Color(hue:…)`, `.white`, `.black`, `.red`, `.green` etc. Name a role.
2. No literal fonts: no `.system(size:)`, no `.font(.caption)` text styles. Use `.role(_)`.
3. No `.tracking`, no `.textCase(.uppercase)`, no tracked or capitalised labels.
4. No gradients anywhere in content.
5. No middle-dot strings, no arrows glued to link text, no decorative dots. Join metadata with commas or put it in columns.
6. No card inside a card, no border-plus-shadow boxes, no Liquid Glass in the content layer.
7. Every interactive element is reachable by keyboard and has an accessibility label; selected state is exposed with `.isSelected`.
8. Every animation goes through the motion tokens and respects Reduce Motion.
9. No invented figures. Sample data is labelled as sample.

## Exports

The tokens live in `App/DesignSystem/` (`Palette.swift`, `Tokens.swift`, `Money.swift`, `Components.swift`).
`Scripts/design-check.sh --table` prints every role's resolved hex value per appearance and every contrast ratio.
