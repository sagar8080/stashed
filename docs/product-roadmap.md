# From personal tool to product

What Stashed needs before other people can use it, set against Monarch, Rocket Money, Copilot and others. Checked in December 2026
against their public pages and this repository. Sizes: S is days, M is one to two weeks, L is longer.

## 1. Blocks distribution

| Gap | Why it matters | Size |
| --- | --- | --- |
| Bank linking needs the person's own Plaid developer keys | Nobody outside software will do this. Needs a small hosted service that holds the keys and passes data through without storing it, or a guided SimpleFIN setup as the default | L, needs a decision |
| No in-app updates | A finance app must be able to ship fixes. The Mac standard is a signed update feed | S |
| No first run | A new person lands on an empty Home. Copilot builds a starting budget while setting up. Offer link, import or sample, then propose budgets, bills and goals from the records | M |
| No crash or problem reports | Failures are invisible today. Offer a local report the person reads before sending | S |
| macOS 27 on Apple silicon only | Limits who can install it. Check what macOS 26 would cost | S to find out |
| Accessibility not checked by hand | VoiceOver, keyboard only, Increase Contrast and Reduce Motion | M |
| No privacy policy or support page | Expected by banks' data providers and by buyers | S |

## 2. Features people expect

In build order.

1. **Alerts that leave the app.** Large charge, low balance, budget nearly used, new recurring charge, price rise. Each with a threshold the
   person sets. Stashed only reminds about payments today. Copilot and Rocket Money both have them. (M)
2. **A review deck.** One card at a time, keyboard first: approve, recategorize, split, dismiss. Copilot, Monarch and YNAB all review this way.
   Replaces the long Review page. (M)
3. **Budget rollover and a flexible budget.** Carry what is left into next month; one number for everything that isn't a bill. (M)
4. **Tags and saved views.** Trips, tax, reimbursable. Totals by tag. (M)
5. **A Home people arrange.** Show, hide and reorder panels. Monarch has this. (M)
6. **A month in review.** Five cards at month end: spent, saved, biggest change, net worth, one thing to do. (S)
7. **Subscriptions as a place of their own.** Yearly cost, price history, a flag when a cancelled one charges again. The data exists. (S)
8. **Property and other assets.** Entered by hand first, so net worth is whole. (S)
9. **Widgets.** Safe to spend and upcoming bills on the desktop, hidden while locked. (S)
10. **iPhone companion and shared households.** Both need encrypted sync first. (L)

Not worth copying: bill negotiation, credit scores and moving money. Each needs a regulated partner and works against privacy.

## 3. Look and feel

1. **Fewer panels on a screen.** Three questions a screen, the rest one click down. Insights and Opportunities stack seven or more.
2. **Merchant marks.** Rows of category squares look alike. Bundle marks for common merchants and draw initials for the rest. Never look one up
   online: the request would reveal where the person shops.
3. **One control style.** System segmented controls and menus sit beside custom tabs and buttons. Draw them all from one set.
4. **Rings for budgets.** Copilot shows a row of rings a person reads in a second. Home's bars need reading.
5. **Colour with meaning at the top.** The lead panel is always navy. Let each area carry its own scene's palette.
6. **Moments.** A goal reached, a month under budget, a debt cleared: a short scene, once.

## 4. Where Stashed is already ahead

Records stay encrypted on the Mac, card choice is worked out per purchase, answers show their calculation, and forecasts give a range. Say these
first when presenting the product.

## Sources

- Copilot: [product](https://www.copilot.money/), [updates](https://www.copilot.money/dispatch), [transactions help](https://help.copilot.money/en/collections/3194194-transactions)
- Monarch: [tracking](https://www.monarch.com/features/tracking), [budgeting](https://www.monarch.com/features/budgeting), [pricing](https://www.monarch.com/pricing)
- Rocket Money: [product](https://www.rocketmoney.com/), [subscriptions](https://www.rocketmoney.com/feature/manage-subscriptions), [budgets](https://www.rocketmoney.com/feature/create-a-budget)
- [Simplifi](https://www.quicken.com/products/simplifi/), [YNAB](https://www.ynab.com/features), [Lunch Money](https://lunchmoney.app/features)

Their pages describe what each company says it offers. Paid accounts were not opened.
