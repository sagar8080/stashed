# Why Stashed looks the way it does

[DESIGN.md](../../DESIGN.md) is the rulebook. This page explains each rule: the research behind it, what the best
finance apps do, and what we chose not to copy. A rule with no reason here is a candidate for deletion.

Citations were checked against the paper, its abstract or an authoritative page. Where the evidence is
convention or argument rather than experiment, this page says so.

## 1. The problem we are designing against

Most new finance interfaces, and most AI-generated ones, share a look: a gradient balance card, a wall of
equal KPI tiles, a donut chart of categories, neon green and red for up and down, glass panels over numbers,
and numbers that count up on every load. Each of these fails a specific principle below:

| Pattern | What it breaks |
| --- | --- |
| Gradient hero cards | Spends the attention colour on branding; decoration in the analytic layer (§ 5, § 4) |
| Walls of KPI tiles | More than four chunks with no hierarchy; no clear first answer (§ 2) |
| Donut and pie charts for categories | Angle and area are read less accurately than position and length (§ 4) |
| Green up, red down as the only signal | Unreadable for about 8% of men; fails WCAG 1.4.1; amplifies loss aversion (§ 7, § 6) |
| Glass over numbers and charts | Apple: no Liquid Glass in the content layer; blur lowers contrast (§ 12) |
| Count-up numbers, chart load-ins | Motion on a frequent interaction; ignores Reduce Motion (§ 10) |
| Alarm-red bad news with no next step | Feeds the ostrich effect: people stop opening the app (§ 5) |
| Mixed precision in a column ($1,204.5 next to $87) | Breaks scanning and comparison (§ 8) |

The app's own early mockups (`Design/Mockups/`) drifted the same way: tracked capital labels, tightened
display letter-spacing, and a dozen unrelated hard-coded hues. They are kept as the counter-example.

## 2. Working memory: one answer per screen

Miller's "seven plus or minus two" was a loose estimate; Cowan's review puts the central limit nearer
**four chunks** ([Cowan 2001](https://doi.org/10.1017/S0140525X01003922)). Sweller's cognitive load theory adds that effort spent
working something out is effort not spent understanding it ([Sweller 1988](https://doi.org/10.1207/s15516709cog1202_4)).

**So:** each screen has one lead figure (`figureLead`, 32 pt) and at most three supporting figures. Overview
leads with net worth; income, spending and net cash flow support it at 19 pt. Derived numbers ("remaining",
"net cash flow", "over limit") are computed for the reader, never left as arithmetic.

## 3. Choosing and pointing

Choice time grows with the log of the options for experts (Hick 1952, Hyman 1953), but newcomers scan menus
linearly ([Cockburn, Gutwin & Greenberg 2007](https://doi.org/10.1145/1240624.1240723)). Pointing time depends on distance and target
size ([Fitts 1954](https://pubmed.ncbi.nlm.nih.gov/13174710)). Apple sets macOS controls at 28 × 28 pt by default and 20 × 20 pt minimum
([HIG, Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)).

**So:** the sidebar is stable and ordered by frequency; whole rows are click targets and the chevron only
signals that (`RowDisclosure`); icon-only controls are at least `Metrics.minimumTarget`; charts take clicks
anywhere in the plot, not only on points.

## 4. Graphical perception and data-ink

For judging quantities, accuracy runs **position on a common scale > length > angle and slope > area >
colour** ([Cleveland & McGill 1984](https://doi.org/10.1080/01621459.1984.10478080), replicated by
[Heer & Bostock 2010](https://homes.cs.washington.edu/~jheer/files/2010-MTurk-CHI.pdf)). Hue, intensity and size are seen pre-attentively,
but combinations are not, and colour variation interferes with seeing shape
([Healey & Enns 2012](https://www.csc2.ncsu.edu/faculty/healey/download/tvcg.11.pdf)).

Tufte argues for maximising data-ink. The counterpoint: embellished charts were read no less accurately and
remembered better weeks later ([Bateman et al. 2010](https://vis.csail.mit.edu/classes/6.859/readings/pdfs/Bateman-UsefulJunk.pdf)).

**So:** aligned bars and lines on a shared, zero-based axis; colour spent only where it means something (gain,
loss, a category, the selection) and everything else neutral; no gradients, shadows or 3D in marks. Analytic
charts stay plain. A memorable visual is allowed only where memory is the point (a year in review, a goal reached).
The Overview's cash-flow diagram encodes amounts as band widths, which reads less accurately, so every band
is paired with its exact figure in a list beside it.

## 5. The ostrich effect

People check their portfolios more in rising markets than falling ones; account logins drop about **9.5%
after market declines** ([Karlsson, Loewenstein & Seppi 2009](https://doi.org/10.1007/s11166-009-9060-6);
[Sicherman et al. 2016](https://doi.org/10.1093/rfs/hhv073)).

**So:** opening Stashed should never feel like a punishment, and it should never hide a fall either. A down month
is a red, filled candle with its minus sign, the way every finance app shows a fall, but it is not an alarm:
`loss` states a fact, while `attention` is reserved for something the person can act on now (over a limit, a
failed import) and always comes with words that say what happened and the next step.

## 6. Loss aversion, framing and mental accounting

Losses weigh more than equal gains ([Kahneman & Tversky 1979](https://doi.org/10.2307/1914185)); rewording the same choice can reverse
preferences ([Tversky & Kahneman 1981](https://doi.org/10.1126/science.7455683)). People budget in mental accounts and under-spend once an
account is used up ([Thaler 1999](https://doi.org/10.1002/(SICI)1099-0771(199909)12:3%3C183::AID-BDM318%3E3.0.CO;2-F);
[Heath & Soll 1996](https://doi.org/10.1086/209465)).

**So:** budgets should lead with what is available, and an overspent category should read as a choice to cover
it from elsewhere rather than a loss. Loss framing is used only where it helps, such as the interest cost of a
smaller card payment. Money kept is green, as it is in every budgeting app surveyed; the figure and its label say how much.

## 7. Colour vision and contrast

About 8% of men and 0.4% of women of European descent have red–green colour deficiency
([Birch 2012](https://pubmed.ncbi.nlm.nih.gov/22472762/)). WCAG 2.2 requires that colour is never the only signal
([1.4.1](https://www.w3.org/WAI/WCAG22/Understanding/use-of-color.html)), text reaches 4.5 : 1
([1.4.3](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html)), and meaningful graphics reach 3 : 1
([1.4.11](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html)).

**So:** the palette is designed in OKLCH, so equal steps in lightness look equal, and verified numerically in
light, dark and both Increase Contrast appearances (`Scripts/design-check.sh`). Gain and loss are green and red,
the convention people read without thinking, and are always carried a second way too: the sign, a triangle, a
word or a shape. WCAG 1.4.1 asks that colour not be the *only* cue, not that it be removed; the apps that serve
colour-blind users best (Robinhood, Copilot, Futubull, Delta) add an alternate palette or shapes on top of green
and red. Every chart series has a cue besides colour. Hairlines (`rule`) are deliberately
below 3 : 1 because they carry no information; edges that do (`ruleStrong`, `dataNeutral`) clear it.

## 8. Numerals and precision

No controlled study shows tabular numerals improve comprehension; aligned columns are a typographic
convention ([`monospacedDigit()`](https://developer.apple.com/documentation/swiftui/font/monospaceddigit())). Ehrenberg's first rule is to round to two
or three effective digits so figures can be compared mentally; it is argued from examples, not tested
([Ehrenberg 1977](https://worrydream.com/refs/Ehrenberg_1977_-_Rudiments_of_Numeracy.pdf)). The leftmost digit dominates perceived size
([Thomas & Morwitz 2005](https://doi.org/10.1086/429600)), and precise numbers are judged smaller than round ones
([Thomas, Simon & Kadiyali 2010](https://doi.org/10.1287/mksc.1090.0512)). We found no experiment on cents versus whole
units in finance interfaces.

**So:** records show cents, because reconciling a statement needs them; summaries show whole units, because
comparing them does not. Chart axes compress further. Signed columns use the true minus sign so they align.

## 9. Progressive disclosure and the aesthetic-usability trap

Put advanced features in a secondary layer, usually no more than two levels, with an obvious way in
([Nielsen 2006](https://www.nngroup.com/articles/progressive-disclosure/)). Attractive interfaces are perceived as more usable
([Kurosu & Kashimura 1995](https://chi1995.chistatic.hosting.acm.org/proceedings/shortppr/mk_bdy.htm)) and can hide usability problems in testing
([Moran 2024](https://www.nngroup.com/articles/aesthetic-usability-effect/)).

**So:** one level of drill-down (row to inspector or ledger). Changes are judged by whether a task gets done,
not by whether a screen looks better.

## 10. Motion

Many reported benefits of animation vanish against equivalent static graphics
([Tversky et al. 2002](https://doi.org/10.1006/ijhc.2002.1017)). Animated transitions between states of the same chart help viewers
track objects ([Heer & Robertson 2007](https://idl.uw.edu/papers/animated-transitions)), but animation is the least effective way to
show a trend ([Robertson et al. 2008](https://faculty.cc.gatech.edu/~stasko/papers/infovis08-anim.pdf)). Motion triggered by interaction must be
possible to turn off ([WCAG 2.3.3](https://www.w3.org/WAI/WCAG22/Understanding/animation-from-interactions.html)), and Apple asks for brief,
purposeful motion that is never the only signal ([HIG, Motion](https://developer.apple.com/design/human-interface-guidelines/motion)).

**So:** two motion tokens, both for state changes. Nothing animates on load. Under Reduce Motion every change lands at once.

## 11. Peak–end and the goal gradient

Memory of an experience follows its peak and its end ([Kahneman et al. 1993](https://doi.org/10.1111/j.1467-9280.1993.tb00589.x)). Effort speeds up as
a goal nears ([Kivetz, Urminsky & Zheng 2006](https://doi.org/10.1509/jmkr.43.1.39)); early on, progress made motivates more, and near the
goal, what remains does ([Koo & Fishbach 2012](https://doi.org/10.1086/663827)).

**So:** savings goals should show "saved" early and switch to "to go" past the midpoint; month reviews should
end on something real and good. Both are open items in the audit.

## 12. macOS conventions

From Apple's Human Interface Guidelines:

- **Sidebars** stay at most two levels deep, shown by default and hideable. Icons take the accent colour.
- **Toolbars** carry at most about three groups, one prominent action on the trailing side, no custom tint.
- **Materials:** Liquid Glass is for controls and navigation, never the content layer.
- **Type:** SF Pro, 13 pt body, 10 pt minimum, no Dynamic Type on macOS.
- **Colour:** dynamic colours with light, dark and increased-contrast variants. An app's accent applies only when the user's accent setting is Multicolor.
- **Charts:** the title states the message, bars start at zero, nothing critical needs interaction, colour is never alone.

**So:** Stashed uses the system sidebar list, toolbar and controls unchanged and follows the user's appearance and
accent. Identity lives in the content: the ink palette, the type roles, the figures and the charts. That is the
line between "native" and "generic": a native app whose content still reads as one product.

## 13. What the best finance apps taught us

| App | Worth learning | What we do differently |
| --- | --- | --- |
| [Copilot Money](https://help.copilot.money/en/articles/10309907-dashboard-line-colors) | Native, Swift Charts; an "ideal pace" reference line that turns green, amber or red; a colour and emoji per category | Category colour and symbol everywhere (SF Symbols, not emoji). Budget meters by pace with a today marker, and the gap in words ("Trending $99 over") |
| [Monarch](https://help.monarch.com/hc/en-us/articles/21846787088916-Using-Reports) | Cash flow as a Sankey coloured by category; "↑ $32,483 (4.5%) 1 month" beside net worth | The same: category-coloured ribbons, and a triangle, amount, percent and period beside the lead figure |
| [YNAB](https://support.ynab.com/en_us/overspending-in-ynab-a-guide-ryWoxEyi) | Overspending is a state to fix, with a supportive tone | Its bars distinguish states by hue alone; ours add words ("over limit") and the sign |
| [Lunch Money](https://lunchmoney.app/) | A desktop-first transaction table; a debit and credit sign preference | We sign every ledger amount the same way everywhere, including the overview ledger |
| [Rocket Money](https://www.thepennyhoarder.com/budgeting/rocket-money-review/) | Subscriptions as a plain list with an action | Pie charts for spending; heavy in-app upsell. We use bars and no upsell |
| [Apple Card](https://support.apple.com/en-us/102329) | A sentence saying how much more or less you spent; fixed category colours | Same fixed colours per category, always beside the name and a symbol |
| [Things 3](https://www.macstories.net/reviews/things-3-beauty-and-delight-in-a-task-manager/) | Whitespace, bold type, colour used sparingly | Our reference for restraint |
| [Linear](https://linear.app/now/how-we-redesigned-the-linear-ui) | Themes generated in a perceptual colour space; a dimmed sidebar so content leads | It imitates native chrome; we use the real thing |

## 14. A correction

The first version of this system (December 2026) read § 6 and § 7 as reasons to remove colour from money: gains and
losses became grey, the cash-flow ribbons lost their colours and categories lost their identity. The result was
clean and also unreadable at a glance, and it looked like every other generated interface. A survey of 35 finance
apps ([finance-app-research.md](finance-app-research.md)) found no established app that does this. The research
asks for a second cue, not for less colour, so the colours came back with the second cue kept.

## 15. Decisions and their reasons, in one place

| Decision | Reason |
| --- | --- |
| Ink-blue accent, hue 272, used only for selection, focus series, links and the primary action | One pre-attentive pop per screen (§ 4); continuity with the existing indigo |
| Greys lean toward the ink hue | Neutrals that belong to the product rather than a stock grey; perceptually even in OKLCH |
| Orange-red `attention`, separate from `accent` | "Act now" must never be confused with "selected" (§ 4, § 5) |
| Green for gain, red for loss, chosen by meaning | Universal convention ([survey](finance-app-research.md) § 1); spending up is red even though the number rose |
| Green hollow rise, red filled fall in the balance chart | Hue for the glance, shape for everyone else (§ 7); the candlestick convention |
| Signed ledger amounts with U+2212, money in green, money out neutral | The pattern in 4 of 5 budgeting apps; the sign carries direction for VoiceOver (§ 7, § 8) |
| One colour and SF Symbol per category, everywhere | Recognition across screens (Copilot, Apple Card, Monarch); 3:1 against the canvas (§ 7) |
| Whole units in summaries, cents in records | Comparison versus reconciliation (§ 8) |
| One lead figure and three cards beside it, each with its change and trend | Four chunks (§ 2); the opening most dashboards use, with the answer to "compared with what?" beside each figure |
| Panels are a quiet fill with no border | Grouping by proximity and tone is enough; borders and shadows add edges without information (§ 4) |
| System sidebar, toolbar and accent | Native behaviour for free: keyboard, VoiceOver, vibrancy, user preferences (§ 12) |
| No load animations, no count-ups | Motion only for state (§ 10) |
| Two weights, six sizes, sentence-case labels | Hierarchy from size and position; tracked capitals read as decoration |
