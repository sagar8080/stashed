# From personal tool to product

What Stashed needs before other people can use it, set against Monarch, Rocket Money, Copilot and others. Checked on December 21, 2026
against their public pages and this repository. Sizes: S is days, M is one to two weeks, L is longer.

## Where it stands

_December 22, 2026._ Everything that can be built from this repository is built. What is left needs a decision, an account or a service.

| Built | Where |
| --- | --- |
| First run | Connect, import or start by hand, then budgets, bills and a goal proposed from the records |
| Ask Stashed proposes changes | A category, rule, budget or goal as a card with **Approve** and Undo |
| Alerts | Five kinds, each with a limit that says how often it would have fired |
| Card benefits | Credits for 17 cards, a checklist, and progress toward a welcome bonus |
| Review deck and bulk edits | One card at a time by keyboard, and several transactions at once |
| Rollover and one number | Under **Budgets**, worked out from the ledger each time |
| Local connector | Read-only, off until turned on, and only on this Mac |
| A month in review | From **Home** and **Overview** |
| Forecasts with odds | Goals and retirement |
| Tags, saved views, an arranged Home | **Transactions** and **Home** |
| Subscriptions | Under **Plan**, with price history and a flag for a charge after cancelling |
| Property | Under **Accounts**, entered by hand and counted in net worth |
| Widget with figures | Safe to spend and the next three bills, only while unlocked |
| Update check and problem report | **Check for Updates** and **Help, Report a Problem** |
| Look and feel | Fewer panels, merchant initials, one control style, budget rings, a colour for each area, and moments |
| Privacy policy and support page | [privacy.md](privacy.md) and [support.md](support.md) |

| Left | What it needs |
| --- | --- |
| Hosted bank linking | A paid Plaid account, a server someone runs, and someone answerable for it. SimpleFIN, set up step by step, is the default until then |
| iPhone companion and shared households | An iCloud container on the developer account, then encrypted sync |
| Installing updates in the app | A signing key and a feed to publish. Today the app says a version exists and opens its page |
| macOS 26 | About 24 compile errors in the assistant code, and a Claude package that requires macOS 27. Checked by compiling only |
| Publishing the privacy and support pages | A place to host them |
| VoiceOver by hand | A person using it. An automatic audit covers names, actions and structure on every screen |
| Merchant logos | Rights to use them. Initials stand in |

Release builds leave out the sample workspace on purpose, so the first run doesn't offer it.

The sections below are the plan as it was written.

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

## 2. What to build next

In build order. The first three are what the leading apps shipped in the last four months.

1. **Ask Stashed that does the work.** It answers questions today but changes nothing. Let it propose a category, a rule, a budget or a goal as a card
   with **Approve** and Undo. Copilot added this in August, Monarch's Goldi in December, and Rocket Money's Rowan asks before acting. Stashed can keep the
   model on the Mac, which none of them claims. (L)
2. **Alerts that leave the app.** Large charge, low balance, budget nearly used, new recurring charge, price rise. Each with a limit the person sets.
   Stashed notifies only about payments today. (M)
3. **Card benefits.** The credits each card gives, what is used and when they expire, and progress toward a welcome bonus. MaxRewards and CardPointers
   charge for this. Cards already holds the terms, limits and fee check. It needs no bank sign-in; adding bank offers automatically would, so leave that out. (M)
4. **A review deck.** One card at a time, keyboard first: approve, recategorize, split, dismiss. Then select several and change them at once. (M)
5. **Rollover and a flexible budget.** Carry what is left into next month; one number for everything that isn't a bill. (M)
6. **A connector for Claude and ChatGPT, on this Mac.** Copilot, Monarch and YNAB all opened one between October and December, through their servers.
   Stashed's can run locally, read-only, off until turned on, and send rounded totals and ids as Ask Stashed does. (M)
7. **A month in review.** The figures are already worked out (`MonthlyRecap`) and no screen shows them. (S)
8. **Forecasts with odds.** Retirement and goals as a chance of success rather than one line. Monarch added this in November. (M)
9. **Tags beyond tax, saved views, and a Home people arrange.** (M)
10. **Subscriptions as a place of their own,** with yearly cost, price history and a flag when a cancelled one charges again. (S)
11. **Property and other assets,** entered by hand first. (S)
12. **A widget with figures.** Today's only opens screens. Show safe to spend and the next bills, hidden while locked. (S)
13. **iPhone companion and shared households.** Both need encrypted sync first. (L)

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
- What shipped lately: [Copilot updates](https://www.copilot.money/dispatch), [Copilot connector](https://www.copilot.money/copilot-money-connector),
  [Monarch](https://www.monarch.com/whats-new), [Rowan](https://www.rocketmoney.com/rowan), [YNAB](https://www.ynab.com/whats-new)
- Card apps: [MaxRewards](https://apps.apple.com/app/id1435710443), [CardPointers](https://apps.apple.com/us/app/cardpointers-for-credit-cards/id1472875808)
- [Simplifi](https://www.quicken.com/products/simplifi/), [YNAB](https://www.ynab.com/features), [Lunch Money](https://lunchmoney.app/features)

Their pages describe what each company says it offers. Paid accounts were not opened.
