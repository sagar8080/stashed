# Stashed · Ask and workspace access

**Native implementation and acceptance plan** · [Open the offline prototype](../../Design/Mockups/stashed-ask.html) · [Design system](../../DESIGN.md)

A person should be able to unlock Stashed, ask why spending increased, check the purchases behind the answer and ask a follow-up without entering a password again. They should also know when an answer is incomplete and what, if anything, leaves their Mac.

## Implementation notes

- Automatic production Plaid reads pass a silent flag to the helper. The helper uses a noninteractive authentication context and scopes the legacy macOS interaction switch to one synchronous Keychain read. The legacy relay waits for a manual request. A shared refusal persists across lock and reopen. **Resume sync** is available in the toolbar and Settings.
- The encrypted workbook now stores optional typed context, account coverage, signed amounts and up to three recent examples per group per period. The examples are a sample of matching postings. The full category amounts come from all eligible postings. Only the existing sanitized tool response goes to a cloud provider.
- The comparison, monthly, composition, largest and recurring views share the same underlying calculation. Ask locally for “What is my net worth?” to inspect dated balances. No cloud tool exposes those balances. The native layout uses a History popover to keep the ledger sidebar available. The inspector moves below the chart in narrow panes.
- Proven zeroes require date coverage. Unobserved months remain gaps. A comparison with one unsupported period can show a recorded subtotal without a delta. Two periods with activity but incomplete coverage show recorded differences without a percentage. Donuts require complete nonnegative amounts. Rolling averages require three consecutive complete months.
- Existing workbook entries remain readable. A session-specific identifier prevents a saved example from opening against changed records. Recalculate with the original question. Restate the period and category if a stand-alone follow-up needs context after unlocking.

## Walk through the design

1. Start with **October spending**. The fictional ledger shows $2,734.60 in October, up $284.60 from September. Travel accounts for $210.00 of that increase. Select Dining to see its purchases. Switch from **Change** to **October** to see why the largest expense and the largest increase are different.
2. Choose **Exclude travel**. Both periods change. The increase falls to $74.60. Verify the result under **View calculation**. Choose **See six months** and select a bar to inspect a monthly total and trailing average.
3. Under **Preview states**, try **Missing history**, **ChatGPT explanation unavailable**, then **Bank access declined**. Only the comparison depends on both months being covered. The last state leaves the answer usable and puts the retry under **Connections**.
4. Select **This Mac → ChatGPT** and choose a suggested question. Inspect the disclosure and try the local option. Use the lock icon to check what remains visible.

The HTML study isolates Ask and uses four scripted questions, simulated connections and invented amounts. It makes no network requests, collects no credentials and saves no settings. Its conversation rail represents the wide layout. The native app retains its five main destinations. Preview controls and demonstration labels stay out of the app.

## 1 · Make interruptions predictable

**Target one owner check per ordinary unlocked session.** Only a manual bank sync can ask macOS for a Keychain password. Treat a third interruption in the same task as a defect to investigate. Count every visible interruption during testing, including system dialogs. A denied user action ends that attempt. Never suppress required authentication to meet a count.

| Situation | Experience | Boundary |
| --- | --- | --- |
| Open the personal workspace | One **Unlock** action with a short explanation. Use the system authentication sheet. | One in-flight operation. Use Touch ID with no password fallback. Offer a separate recovery-key path. |
| Navigate, inspect results or ask locally | Continue immediately. No status banners on success. | No provider token, bank vault or model catalog reads for navigation. |
| Automatic sync needs access | Keep the last successful update time visible. Show **Bank sync paused** once under Connections. | Do not initiate interactive authentication in the background. No retry on timers, focus changes or sibling banks. |
| Choose **Resume sync** | Show which service needs access, then make one foreground attempt. Keep other services usable. | Preserve cursors and previous sync settings. Never silently retry a denial. |
| Ask with ChatGPT | Use **Preview** in the composer. Show exactly what will be sent and offer **Answer on This Mac**. | Per-question consent is separate from authentication. Never send a draft, replay a failed request or change providers silently. |
| Change bank access or recovery credentials | Confirm the action in the unlocked workspace. Use silent Keychain operations. | Bind the result to the action and current workspace. Cancel on lock or account change. |
| Lock, sleep, switch Mac users or close the workspace | Hide records, answers, previews and draft text immediately. Reopen at the last saved conversation after unlock. | Cancel pending work and discard late results. Keep existing 5, 15 and 30 minute inactivity options and five-minute default. |

**Engineering priority.** The current code already reuses short-lived ChatGPT access, shares a read key within a bank helper connection and pauses related links after a refusal. Those changes reduce repeated reads. They do not prevent the first background request from opening a dialog. Test silent access on each supported Keychain implementation. If silent access fails, pause the affected service. Only a deliberate bank sync or a confirmed update to an existing bank’s investment and loan access can request Keychain interaction. Keep automatic updates running when already authorized.

Use a single coordinator for interactive requests. Coalesce only identical requests in the same workspace session. Never merge approvals across providers, profiles or purposes. Keep the bank key inside the helper and the renewable ChatGPT session in Keychain. The coordinator holds operation state, never passwords. Show a single **Connections** row with last successful sync, affected service and one action. Quietly clear it on success. A stale bank feed must remain distinguishable from a gap in an account’s history.

**Upgrade test.** The local Debug configuration signs ad hoc. [Apple TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/) explains why that identity changes across builds. Test an in-place upgrade of two builds signed with a consistent development identity for the app and helpers. Compare their designated requirements and count actual prompts on a test Mac. Report first install, upgrade and routine use separately. macOS controls its own prompts, so a universal two-dialog guarantee would be misleading.

## 2 · Make the financial answer the page

The reading order is **question → scope → result → explanation → evidence**. A person should be able to stop at any point.

- **Start.** One question field, recent conversations and three or four examples chosen from supported calculations. Free-form questions and follow-ups remain the primary input. No model setup on the empty screen.
- **Result.** Put the period, currency and any exclusions directly under the question. Lead with one exact figure and the signed difference. Explain the largest contributing change and the strongest offset in one or two sentences. Say which amounts changed. Do not invent a reason for a purchase.
- **Evidence.** Select a mark to inspect the category, period totals and matching entries. **View calculation** shows exact operands and exclusions. **Sources** shows coverage by account, last sync and the provider. Keep the redacted sharing record available there. Private merchant names must remain masked in labels, accessibility descriptions, history and copy actions.
- **Follow-up.** Keep the editor in a stable bottom region. Offer two or three relevant next questions. Show inherited dates, accounts and filters with an explicit way to remove each. A follow-up stays in the same conversation. Replace horizontal page tabs with searchable history. Keep rename, delete, retry and copy in context menus.
- **Sizing.** Use the native split view and the existing palette, type roles and category symbols. At wide widths show the inspector beside the chart. When the actual detail pane cannot fit both, move evidence below the chart or into a sheet. Collapse history first. Bound the approval preview independently from the editor. Keep actions visible with long text and keyboard navigation.

| Question | Primary visual | Accuracy rule |
| --- | --- | --- |
| Why did spending change? | Signed category bars around zero, with a switch to absolute totals | Sum every contribution to the exact difference. Exclude transfers and net refunds. Preserve negative values. |
| How has spending trended? | Monthly columns and an optional trailing average | Require contiguous covered months. Show gaps and distinguish the current partial period. |
| Where did it go? | Ranked bars with an optional donut for a complete, nonnegative composition | Keep uncategorized amounts explicit. Use signed bars when refunds make a slice negative. |
| What were my largest purchases? | Ranked purchases with dates and proportional bars | Keep merchant privacy and link only to the matching rows. |
| What repeats? | Upcoming dates and cadence with the last observed charge | Distinguish a predicted renewal from a posted charge. |
| What is my balance? | Dated figure and history only where evidence supports it | Separate reported balances, estimates and cash flow. Never draw a trend from a single observation. |

For missing coverage, show the supported subtotal and the specific gap. Omit an unsupported comparison, including its percentage. For an ambiguous question, ask one focused clarification. If model prose fails validation, keep the local result and offer a local explanation. If there is no verified result, show the reason and a recovery action.

## 3 · Sequence the work

| Order | Deliverable | Implementation and exit check |
| --- | --- | --- |
| 1 | Prompt baseline and connection recovery | Trace synthetic operations through `AppState`, `WorkspacePrivacyMonitor`, `ChatGPTVault`, `AppState+Plaid` and `BankSession`. Record only reason, foreground or background, outcome and count in test runs. Verify one unlock, no spontaneous prompts, no repeat after refusal and one explicit retry. |
| 2 | One complete comparison | Extend `AssistantBook` and `AssistantTable` with optional typed period, metric, coverage and local evidence references. Build a common answer presentation for local and cloud results. Use ledger decimals and validated references. Never parse prose or infer chart semantics from a translated title. Keep old saved answers readable with a table fallback. |
| 3 | Native Ask layout | Update `WorkbookView`, `WorkbookEntryView` and `WorkspaceView`. Build the stable editor, history, selectable bars, inspector and bounded sharing sheet. Open a saved answer after the ledger changes and verify it remains labeled with its calculation date. Offer **Recalculate** before linking to changed records. |
| 4 | Extend and verify | Add trend, composition, recurring and ranked views by supported question type. Test empty, partial, refunded, mixed-currency, masked, stale, cancelled, offline and failed-model cases. Ship only the views that reconcile. |

**Release checks**

- Run the same fictional case locally and through a mocked cloud turn. Require cent-for-cent agreement across headline, chart, calculation and matching ledger rows. Require $284.60 before and $74.60 after the exclusion. Never combine currencies without an explicit conversion basis.
- Exercise one unlock, navigation, three questions, a follow-up, multi-bank pagination, a declined request, a deliberate retry, idle lock and explicit lock. Check for late callbacks, repeated prompts or a hidden modal. Inspect visible system prompts separately from internal request counts. Use disposable accounts and synthetic records.
- Use `Scripts/check.sh --ui` and `Scripts/verify-bank.sh`. Extend `Scripts/AskLayoutProbe.swift` for long answers, five-line drafts, cancelled approval, changed providers, and lock during a response. Test 830 × 580, 1240 × 868 and wide windows in both appearances and Increase Contrast. Keyboard and VoiceOver must reach every figure, disclosure, action and fallback.
- On a documented reference Mac with a 10,000-row synthetic ledger, target p95 under 100 ms for visible input feedback and under 300 ms for opening a saved answer. Measure provider latency separately. Check cancellation and navigation while a calculation is running.
- Give five people the fictional comparison. At least four should identify the increase and largest driver within ten seconds, find the relevant purchase without help, and distinguish local from shared questions. A mistaken belief that private data was sent, or that a partial result was complete, requires another design pass.

**First review milestone.** Demonstrate the October comparison, exclude travel, inspect the three travel purchases, simulate denied bank access and keep asking locally. Validate that whole path before adding more chart types.
