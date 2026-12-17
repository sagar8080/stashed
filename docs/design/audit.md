# Stashed interface review

Use [the design system](../../DESIGN.md) for every destination. Check new screens with fictional records. Keep captured windows, exported records, assistant messages and credentials out of the repository.

## What to verify

| Area | Expected behavior |
| --- | --- |
| Pulse and Insights | All available net worth history opens by default. Missing balances break the line. Estimates remain labeled when an account is excluded. Transfer-only months without coverage leave gaps in the average. |
| Spending and Cash flow | Categories use the same colors across views. Refunds affect net spending. Follow a branch to its transactions. |
| Investments, Goals and Opportunities | Chart points agree with the projection at the selected horizon. Saving more is a hypothetical change. Switching currency clears the scenario. |
| Ask Stashed | The answer precedes supporting figures. A cloud approval names the recipient and shows the reviewed wording, with local and cancel actions. Stop remains available during preparation and response. No internal messages appear in the conversation. |
| Today, Overview and Recurring | Forecast dates stay independent of the month in the other tools. Overview opens across all time. Calendar and month controls agree. |
| Accounts, Net Worth and History | Missing reports stay distinct from zero. Changing account or currency resets the relevant selection. |
| Transactions, Review and Categories | The amount remains visible at compact width. Switching time periods clears a previous day selection. Merchant privacy changes invalidate pending approvals. |
| Budgets, Savings, Credit Cards, Shopping and Patterns | Actions lead to editable plans or evidence. Changing currency dismisses an open plan editor. |
| Settings, imports and recovery | Settings separates banking, general preferences, assistants, privacy and backups. Screen sharing hides Settings and the menu balance. Locking closes the personal workspace. |

## Repeatable checks

- Run `Scripts/design-check.sh` for the palette and source rules.
- With an existing Debug build, run `Scripts/verify-workspace-lock.sh "$derived"` to exercise synthetic ledger, lock, assistant and calculation checks.
- On a logged-in Mac run `Scripts/check-ask-layout.sh "$derived"` to check the starter and retry flows in four appearances. The test cancels each preview, then exercises Send and Stop using an offline assistant and disposable records.
- Run `Scripts/benchmark-navigation.sh "$derived"` separately for a large fictional ledger. It checks every destination at the minimum window size and reports main-thread delays. Keep heavy builds idle while measuring.
- For manual review, include VoiceOver, reduced motion, high contrast, very long account names, missing months and offline banks. A fit check cannot establish readability, real bank freshness or provider reliability.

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
