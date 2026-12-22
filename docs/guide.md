# Stashed guide

How to build, use and verify Stashed. For a product overview, see the [README](../README.md).

Stashed is a native, local-first personal finance app for macOS 27 and later. Release builds start locked. Debug builds include a fictional workspace. The personal workspace stores accounts, posted transactions, balance history, category edits, budgets, goals, and reward rules in a SQLCipher-encrypted database.

## Run

Open **Stashed.xcodeproj**, select **Stashed** and **My Mac**, then press **⌘R**. Use Xcode 27 with the macOS 27 SDK or newer. Stashed runs on macOS 27 and later, on Apple silicon. The first build downloads the pinned packages, including MLX for the model helper, which also needs Xcode's Metal Toolchain: run `xcodebuild -downloadComponent MetalToolchain` once. The Run configuration signs the app and its extensions locally. Use the [release runbook](release.md) for the unsigned rehearsal, signing, notarization and draft distribution.

To build a local development app for Apple silicon from the command line, run the following command.

```sh
xcodebuild -project Stashed.xcodeproj -scheme Stashed -configuration Debug \
  -destination 'generic/platform=macOS' -derivedDataPath build/DerivedData \
  ARCHS=arm64 build
```

The resulting bundle is `build/DerivedData/Build/Products/Debug/Stashed.app`. It contains the development workspace and must stay local.

The default Debug build uses ad hoc signing. A rebuild changes its code identity, so macOS may ask for Keychain access again. For regular use, [configure local Developer ID signing](release.md#personal-installation) and use `Scripts/sign-local.py build` for each update. Keep Keychain access controls in place. See [Apple’s code signing guide](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/).

## Bring in your data

Choose **Add data → Plaid** to link checking, savings and credit card accounts. Connect each institution so Stashed can match payments between accounts and show the purchases behind a card bill. Expand the Plaid status in **Overview** to check how far back each account goes and inspect any unmatched transfers.

Statements are optional. They can extend your history, cover an unlinked account or supply another reported balance to check a change. Drop files into the unlocked personal workspace or choose **Add data** and select your statements. Stashed reads the files locally and opens All Time Overview when records are added. You can mix accounts and file formats.

If an account belongs to someone else, expand it in **Accounts** and choose **This account isn’t mine**. Restore it with **Include in my finances**. This keeps the original records. In transaction details, **Purpose** corrects the accounting treatment of an unlinked entry. Choose **Use statement evidence** to remove that correction.

**The import receipt** shows how many files were added, unchanged or left out. Valid documents can finish even when another file is unreadable. Choose **Inspect files** to check an exception, or **Undo import** to remove the newly added batch. A later statement can supply the missing side of a transfer. Stashed then recalculates the affected totals automatically.

- **SimpleFIN** opens the Bridge setup page and accepts a single-use token. The app saves the resulting access URL inside the encrypted ledger, so it can be read only while the workspace is unlocked. The first synchronization requests up to 89 days of posted history, subject to each institution's availability. Subsequent requests overlap the previous sync by five days to pick up late postings. Long gaps backfill in batches. Settings includes manual sync and disconnect controls. [SimpleFIN protocol](https://www.simplefin.org/protocol.html)
- **Plaid** uses a bank helper bundled with Stashed. You supply your own [client ID and secret](https://dashboard.plaid.com/developers/keys). The helper requests Transactions only. Stashed can read US account information, cached balances and posted activity. It has no operation for sending money or changing a bank account. See the [security review](plaid-security.md) for limits on local deployments.
  - **Set up.** Unlock Personal, open **Add Data → Plaid**, then select the environment before entering your keys in the two masked fields. Stashed manages encryption and the connection to Plaid. Bank login takes place in your browser. Keep developer credentials out of imports, shell commands, chat and screenshots.
  - **Sandbox.** Enter the Sandbox secret, choose **Open Sandbox Link** and use a [fictional institution and test credentials](https://plaid.com/docs/sandbox/test-credentials/). Return to Stashed and choose **I’ve finished**. Test data stays in a separate memory-only preview. Choose **End test** to remove the link before leaving. Locking clears the local preview and closes the helper session. It cannot revoke the remote test connection.
  - **Personal (Production).** Use the Production or Trial secret. Choose **Continue to Plaid**, authenticate on your Mac, approve the accounts in your browser and return to **I’ve finished**. The first sync runs on approval. Choose **Link another institution** to reuse the saved credentials. Each bank has an independent cursor and history status. Pending authorizations stay out of totals. Stashed requests up to 730 days of history, subject to availability. Earlier statements can fill gaps.
  - **Matching.** Stashed looks for matching institution, type, currency and account suffix supported by posted activity or balance evidence. If it asks for a destination, select the existing account that holds those statements. Choose **Create a new account** only for a separate account. Repeated reports of one posting share a ledger row. Ambiguous postings or contradictions with a verified interval pause that bank’s update. Compare the original statement and review the account or import before retrying. Other banks can continue.
  - **Pending imports.** Under **Settings → Banking → Plaid updates while unlocked**, the default **Finish pending imports** checks an approved link up to four times for unfinished history or category updates. A lock cancels the timer. Unlock resumes any remaining checks. If you previously turned off automatic reads, **Manual only** stays selected. Choose **Finish imports and refresh periodically** to also update completed links. For a bank that needs attention, open **Manage Plaid connections** and choose **Sync** to retry or resolve the account match.
  - **Missing deposit.** Press **⌘R** to check the existing feed. Under **Add data → Plaid**, compare the last bank check with the last Stashed sync. Use **Find a missing deposit** to look up the account and posting date. An optional amount narrows the search. Verification can recover a uniquely identified posting.
  - **Request bank refresh** is separate. Only confirm the free Trial if the connected team is currently on that plan. Other plans can incur a charge. With automatic checks enabled, Stashed checks the feed again after 30 seconds for delayed entries. It never automatically repeats the refresh request.
  - **Optional investments and debt.** For an existing local link, choose **Add investment and loan details**. Verify the free Trial plan before proceeding. Stashed checks which details are available for that link. If access is already granted, supported details refresh directly. If a browser opens, complete the consent flow and return to **I’ve finished in Plaid. Enable Trial details**. Keep the original link if the institution does not offer those details. See [product consent and billing](plaid-security.md). Use **Sync** for subsequent updates, or enable periodic sync.
  - **Managing links.** Open **Settings → Banking → Manage Plaid connections** to sync, rotate a secret with **Update credentials**, or disconnect. The replacement secret must match the original client ID. Disconnect before erasing the workspace, replacing it with a backup or moving to a new Mac. Stashed keeps imported history. Removing a link does not restore a [Plaid Trial slot](https://support.plaid.com/hc/en-us/articles/39994173227159-What-is-the-Plaid-Trial-plan).
  - **Upgrading from direct Plaid.** Earlier direct links remain inactive. Revoke each old link through your Plaid account before selecting **Remove old credentials** and connecting through the built-in helper. Review prior Sandbox imports before trusting totals. Earlier builds did not reliably distinguish Sandbox from Personal records, so Stashed leaves existing entries intact. Old backup files may still contain the previous credentials.
- **Statement** accepts PDF, CSV, Excel workbooks (`.xlsx`), OFX and OFX-based QFX up to 64 MiB per file. Stashed asks you to unlock your personal workspace before reading a statement. PDF tables are read locally, with on-device OCR for scanned pages. Workbook expansion, PDF rendering and import rows have additional limits. For an older Excel `.xls` file, export a copy as `.xlsx` or CSV. Excel imports expect a single populated transaction sheet. Imports read day-first and month-first dates, written month names, comma or point decimals, currency symbols and column headers in English, German, French, Spanish, Italian, Dutch and Portuguese. When a file leaves the date order or decimal mark ambiguous, Stashed follows your Mac's region and says so in the review.
- **Review first** is optional. Select it before choosing files to inspect a statement manually. The preview shows the transactions and their signed amounts. Use the purchase-sign control for exports with a single amount column. Separate debit/credit columns carry their own direction. Confirm the destination account, closing date and signed balance. Credit card debt is negative. PDF imports can prefill these from the statement. The importer flags unreadable postings and conflicting printed totals for review. Reuse the same account for later statements.
- **Manual** records an asset or liability with its observed balance. Enter debt as a negative amount.

### What to include for a complete picture

Pick a reporting period and cover the same dates for every account. Include the closing statement immediately before the period where available, so the first month has a starting balance. Use one Stashed account per real account across imports.

| What you want to understand | Records to include |
| --- | --- |
| Spending and refunds | Every checking account and credit card, including closed cards used during the period. Card purchases explain what you bought. The checking payment and card credit settle the balance. |
| Savings | All savings accounts, including high-yield savings accounts, and linked cash accounts. Include interest credits and fees as separate postings. |
| Other cash movements | Payment apps that hold a balance, cash you track separately, and transfers to or from brokerage accounts. Check whether a wallet simply mirrors a purchase already shown on a card. |
| Net worth | Dated balances for checking, savings, investments, retirement accounts and any other assets you track, plus outstanding balances for credit cards, mortgages and other loans. Use negative balances for debt. Compare assets and liabilities on the same date in each currency. |

Open **Overview** and choose **Review transfers** to look for missing sides of payments. Under **Balance check**, choose **Show accounts** to compare coverage dates and unexplained changes. Matching both sides of a transfer prevents double counting. A zero difference verifies the recorded change for the accounts shown. It cannot establish whether an entire account is missing. Investment values can also change between statements without a cash transaction.

### How Stashed identifies an account

OFX and QFX use the institution and account identifiers supplied by the bank. For PDFs and spreadsheets, automatic posting requires a recognizable institution, account type, last four digits, currency, closing date and reconciled opening and closing amounts. A subsequent masked statement also needs evidence such as a matching balance on a shared date. A matching filename or four digits alone is insufficient.

If a document lacks this information, select **Inspect files**. You can also use **Review first** before choosing the file.

In review, choose an existing account or create one with its name, bank, type and last four digits. Stashed blocks a PDF if its printed account ending differs from the one recorded for that account.

### When the balances differ

Stashed adds the signed transactions to the opening balance and compares the result with the printed closing balance. For cards, debt is negative and a credit in your favour is positive. When both balances and the closing date are present, Stashed can try the opposite purchase sign. It switches only if the rows reconcile exactly. Separate debit and credit columns and explicit CR or DR marks keep their direction. A sign you choose manually stays in effect.

When a readable statement has a balance difference, automatic import saves it under **Needs review** and continues with the other files. In **Review first**, choose **Import for review**. For a PDF, **Try table layout** can also read the page images on this Mac. A file with unreadable pages, conflicting account identities or incomplete rows still needs a corrected source.

Open **Imports** under **Activity** in the sidebar or choose **Resolve** on the import receipt. The signed amount under **Still needed** is the printed closing balance minus the calculated balance. A positive difference means the recorded activity is too low. Check for omitted deposits, repeated purchases and reversed signs. A negative difference means the activity is too high. Check for fees, missing purchases and repeated credits. When the statement and one of your accounts end in the same four digits, that account is already chosen. A matching bank and account type is only suggested. Entries that need a decision come first: repeats, missing descriptions and amounts with too many decimal places.

Choose the destination account. Edit incorrect entries, remove duplicates or add a missing transaction from the original statement. **Save row edits** keeps unfinished changes across locks. **Add transactions** checks the dates, account and available balances again. Stashed never inserts a balancing transaction. Drafts stay outside reports and net worth until posted. **Discard draft** removes only the pending import.

The encrypted workspace stores structured draft rows and account details without retaining the original document or its path. Keep the original statement for comparison.

### Overlapping statements

In manual review, the preview says how many of the file's transactions are already in the ledger and how many are new, and only the new ones are added. A matching posted identifier counts as already recorded. For rows with different identifiers, manual review checks the account, amount, merchant description and dates up to three days apart. Each posted entry can match only one incoming row. A pending authorization cannot hide a posted purchase. Automatic matching across statement formats also checks the reported balances and repeated purchases before reusing identifiers.

Money arriving in a credit card or loan account is treated as a payment or a card credit, never as income. Money in that nothing explains stays uncategorized until you say what it is.

### Categories

Stashed uses [Plaid’s personal finance categories](https://plaid.com/docs/transactions/pfc-migration/) for bank activity. Detailed codes take precedence over guesses based on merchant names. Your edits, splits and rules take priority. When a linked posting already has a category on an independent statement, Stashed preserves it. The next sync refreshes available history for older links without importing the same charges again.

An **Unclassified purchase** counts as spending even when its exact purpose is unknown. If a local model is available, Stashed asks it about eligible expenses using a cleaned merchant name and an amount range. The model can choose an ordinary expense category. It cannot change amounts, turn spending into income or declare a transfer. Stashed applies high-confidence estimates when the evidence agrees and identifies the model in transaction detail. You can correct these estimates or disable future estimates under **Settings → Assistants → Categorize unclassified purchases on this Mac**. Ambiguous entries stay available for review.

**Other** represents entries carrying that category. **N more** combines smaller named categories for display. Choose **Show all** to see them individually. **Others – Personal** is a merchant privacy label and has no effect on spending categories.

### Private merchant names

Open a transaction and enable **Private merchant**, or enter its billing name under **Settings → Privacy** before importing. Stashed masks matching past and future names and notes. To show a name again, open a matching transaction, turn off **Private merchant** and confirm. Different billing descriptors may need separate selections. When a charge appears under a shared processor, the setting can cover several purchases billed under that same name.

The original stays in the encrypted ledger for reconciliation. This setting cannot change the bank statement, earlier exports or information already shared. Check free-form notes and saved questions for nicknames before sharing your screen.

**Activity ▸ Categories** lists every category under its group, such as Coffee and Groceries under Food. Add a category and choose or name its group, rename one, merge two by renaming one to the other's name, move one to another group, or delete one of your own that nothing uses. A budget named for a group covers every category in it. **Plan ▸ Budgets** lists this month's spending that no budget covers, by category, and a budget on one category offers **Cover all of** its group, which also absorbs any narrower budgets inside that group so nothing is counted twice.

### Bring older transactions up to the current categories

Transactions keep the category they were imported with. When the merchant list has grown since, **Activity ▸ Categories** shows how many stored transactions it would now read more specifically, with each move and its count, such as 214 from Dining to Coffee. **Update** applies them. Only categories an earlier version of the list assigned are touched: a category your bank's file supplied, one you set yourself, and your rules stay as they are. Money in that was labelled income only because nothing explained it becomes uncategorized.

**Hide from pickers** in a category's menu puts it away without changing any transaction that uses it. Hidden categories sit in their own section at the bottom, each with **Show**.

### Merge two accounts that are one

If an import and a bank connection remain separate after matching, check for duplicate accounts. **Accounts** under **Money** lists pairs that look like one under **Possibly the same account**: same type and currency, and the same last four digits, the same balance on the same day, or the same name. **Merge** shows what would move and what the two already share before anything changes; **Not the same** stops the suggestion. Any account's detail also offers **Merge with another account**.

The connected account is always the one kept, since the bank would report it again otherwise. Transactions only the other account had move across with their edits, splits and tags; transactions both had are kept once. Recorded balances, rules and import history move too. A merge cannot be undone.

After a merge, statements for that account are imported into the kept account, and a bank sync leaves out any new transaction a statement already supplied.

### Charts

Open **Spending** to go from the month's total to a category, its merchants and their transactions, or **Cash flow** to trace the branches of the Sankey diagram. The month control at the top of Spending, Cash flow, Trends and Changes chooses the period for every chart on the screen. Use the four tabs at the top of **Insights** to answer different questions.

- **Trends** shows the 12 months ending with the month you choose. The current month runs to date. Choose **Same days** to compare each month through today’s day number. Select a bar to update the amount, date range and income gauge together. **See entries** opens the postings behind the selected figure. The rolling average requires three covered, comparable periods. With monthly limits, the current spending view shows budget use.
- **Changes** explains a change using a waterfall and merchant comparisons. Each bubble represents a category. Its position shows how often you bought something and the average cost. Area represents gross purchases, excluding housing.
- **Calendar** shows individual purchases and daily totals. Select a day or test how changing daily spending would affect the forecast.
- **What if** compares hypothetical growth paths. Change the time horizon and monthly contribution to see how much comes from deposits and how much depends on the assumed return.

**Opportunities** previews possible monthly spending cuts. **Goals** shows how extra contributions change a target date. **Investments** lists its assumptions first and projects nothing until you enter an amount. These controls do not place trades or move money.

Choose **Home ▸ Overview** for all recorded activity. **All screens** lets you search by name.

- **Overview** starts with **All time**. Choose **Month → Income details** to see paychecks, other income and corrections by posting date. Select a line to inspect its entries. If a deposit is missing, check the excluded credits below it. An unresolved deposit with payroll wording appears under **Possible paychecks**. Verify its purpose in Transactions before counting it. Pending and future deposits stay outside posted income. **Income & spending** shows earnings and categories after refunds. The difference only covers classified entries. **Money movement** shows how much moved from each account on the left to each destination on the right. Select an account to filter the list, then select a transfer to inspect its postings. Each linked route counts once on its departure date. A transfer in transit appears separately from reported balances.
- **Transactions** lets you correct the financial purpose separately from the category of an unpaired entry. Choose **Use statement evidence** to remove a purpose override. Unresolved amounts affect their account balance check while remaining separate from earnings and expenses.

- **Home** shows the month under the forecast: spending pace against the month before, a calendar shaded by each day's spending, income stepping down through its categories to what is left, each category against its usual month, six months of income and spending, the bills and pay due in the next 30 days, and the findings worth acting on.
- **Home ▸ Overview ▸ Month** draws the pace, calendar, category and six-month charts for the selected month. Select a calendar day to see its purchases and refunds. A return arrow marks days when refunds exceed purchases. Days after the end of the records are unavailable.
- In **Activity ▸ Transactions**, open **Spending breakdown** to compare spending day by day and see the category shares. Choose a category to see its transactions. Choose **Everything else** to expand the remaining categories. The headline includes excess refunds, which are shown separately from the shares.
- **Spending ▸ Patterns** shows each category over six months beside its own usual level, the merchants that took the most, and the days of the week money goes out on.
- **Plan ▸ Budgets** draws each budget's spending against its limit and last month, and ranks the spending no budget covers.
- **Accounts** splits what you own by account and draws each account's balance over six months.
- **Recurring** shows how much of the month's income the expected payments take, split by category.

### What the totals rest on

Home and Overview show a panel when the ledger has something it cannot vouch for: a period between two recorded balances whose transactions do not add up to the change, pairs that look like one transaction imported twice, likely transfers waiting for a yes or no, transactions with no category, and months with no transactions between months that have them. **Show detail** lists them by account, and a likely duplicate can be hidden from there, or all of them at once with **Hide all**. Hidden transactions leave every total but stay in the ledger.

### Start over

**Settings ▸ Backups ▸ Erase Personal Workspace** deletes the ledger and its keys from this Mac after a confirmation. It cannot be undone. Backups you exported are separate files and still open with their recovery key. Opening the personal workspace afterwards starts an empty one and shows a new recovery key.

### Remove an import

To rename an account, open **Accounts**, expand it and choose **Rename**. The new name appears everywhere in Stashed, and **Use original name** restores the one your bank sent. Account pickers also show the bank and last four digits, so two cards with the same name stay distinct.

**Accounts** under **Money** lists every statement import and bank sync under **Imports**. **Remove** takes out the transactions only that import brought in, with any edits to them; transactions another import also reported stay. Import the file again to bring them back.

### Import several years of PDF statements

1. Unlock your personal workspace and press **⌘I**. Choose the monthly PDFs or drag them into Stashed together. Include one statement for one account per PDF.
2. Watch the file count while the readers work. Open **History** after the batch finishes. A repeated file with unchanged content adds no new postings.
3. If you prefer to check each destination, enable **Review first** before choosing files. The manual workflow also offers **Import matching PDFs** for a group of reconciled native PDFs belonging to one confirmed account.

Stashed reads common bank and card layouts, including supported debit, credit and running-balance columns. PDF section headings and on-device text recognition still expect English. An unreadable or ambiguous PDF may require the bank’s CSV or Excel export. For a password-protected PDF, unlock and export a readable copy locally before importing it.

### Two readings of every PDF

When the default reader produces rows it can import, Stashed reads the same PDF a second time on this Mac from the page images, with Apple Vision's table recognition, and compares the two. A posting counts as confirmed when both readings give it the same day and amount. The review says when the readings agree, or lists each row where they differ: a different amount, a different day, or a posting only one of them found. The second reading never changes the rows; they always come from the default reader.

Automatic intake sets aside a document when the two readings disagree. In manual review you can inspect and resolve the difference. Image recognition can drop a minus sign or misread a digit, so when the rows reconcile to the printed balances the difference is usually in the image reading. A difference in a posting's day or the closing date is one the balances cannot settle, so it pauses **Import matching PDFs** for that file. When the page images cannot be read with confidence, the review says a second reading was not possible. CSV, Excel, OFX and QFX files are not read twice.

### Read a difficult PDF

Open the original PDF in the unlocked statement importer. If the default reader mixes columns or misses rows, open **PDF reader** and choose **Recognize table layout on this Mac**. Apple Vision reads the page images and looks for rows and columns, including empty debit or credit cells. It runs on-device without additional setup. [Apple document recognition](https://developer.apple.com/documentation/vision/recognizedocumentsrequest)

For a second reading, use **PDF reader → Show Docling converter and guide in Finder**. Double-click **Convert Statements.command**, select your PDFs, and choose a private output folder. The optional converter needs a local model installation once per Mac. It writes a separate `.stashed-extract` for each PDF. Choose **PDF reader → Choose Docling extraction…** while reviewing the corresponding original. Stashed checks that both files match and shows the extracted transactions with their page and row references. The extracts contain plaintext financial information. Delete them when you finish reviewing. [Local Docling setup and conversion](../Tools/Docling/README.md)

Check money in, money out, the account and the closing balance before posting. When the PDF includes opening and closing balances, the review tells you whether the extracted amounts reconcile. Both table readers require individual review. Posted transactions appear in the ledger and History, including statements from earlier years.

A CSV can contain the following columns, separated by commas, semicolons or tabs. Dates can be YYYY-MM-DD, M/D/YYYY, D/M/YYYY or written out, such as 3 Nov 2026. The parser accepts **description** as an alternative to **merchant**. A file with no header row is read when exactly one column holds full dates and exactly one holds amounts with cents; the review says which columns Stashed chose. When a download prints its beginning and ending balances above the table, Stashed prefills them and stops the import if the transactions do not add up to the ending balance.

```csv
date,merchant,amount,category,id
2026-11-02,Example Payroll,3200.00,Income,pay-1102
2026-11-03,Example Market,-54.27,Groceries,tx-1103
```

Import each real account through one source to keep the ledger consistent. Account and transaction identifiers are scoped to their source. In Debug builds, use the workspace switcher to return to the fictional ledger. Changes there last for the current app session.

## Use the ledger

**Home** opens first. The sidebar has eight areas: **Home**, **Activity**, **Spending**, **Plan**, **Cards**, **Accounts**, **Investments** and **Ask Stashed**. An area with several screens shows them as tabs at the top of the window. Press **⌘K** to ask a question. The eye button hides the figures for screen sharing. Lock the workspace when you leave the Mac.

A count beside **Activity** shows how many items wait in Review, and **Imports** appears below it when a statement needs your attention. Use the chevron beside **Accounts** to reveal individual accounts. Open **All screens** above the settings button to find any screen by name. The Navigate menu lists the areas with their keyboard shortcuts.

- **Home** shows what one cash account can spend before its next pay. It subtracts bills due before payday, goal contributions and your cushion from the balance. Editing a cushion affects the selected account only. Existing shared cushions remain the default until you change them for that account. A deposit expected today appears in the forecast and becomes spendable when posted. Each goal reserves a share of its monthly contribution for the days before payday, using the actual number of days in each month. Beside it, a chart follows the balance for the last two weeks and the next 30, 60 or 90 days, with the range implied by usual spending. Select a date or use the previous and next day buttons to inspect the estimated closing range and expected payments. **Lowest** returns to the lowest end of that range. **Try a change** shows where the balance would go after a purchase today without changing the ledger. When an account's records end before today, as after importing a statement, Home carries the balance forward for up to 45 days: it applies the pay and bills expected since and the higher end of usual spending, marks the figures with a tilde and says which day the records end. Bills that fell on days without records are not reported as late. Budgets appear as rings, those using the largest share of their month first. A ring that closes with a second arc around it has gone over. Choose one to open its monthly details. Items that need attention and payments due before payday come next, then your net worth over 3, 6 or 12 months or all time. During the first week of a month, a short review of the month before appears here too. Every figure is worked out on the Mac. **Worth a look** suggests one next step at a time, such as the goal closest to its target. Use the arrows to see the others.
- **Overview** opens in **All time**. A line under the title says which accounts and dates it covers. The date range covers the first and last visible posted entries in the selected currency. Net worth uses the latest known balances. When only one account is tracked in the selected currency, Overview shows **Account balance**. Select **Month** to narrow the statement and ledger to one month. Select a headline to see the balances or posted transactions behind it. Income includes pay corrections. Spending includes refunds even when a category has more refunds than purchases. The ribbons rank categories by net cost. When more than seven have spending, the first six appear individually and a counted branch holds the rest. Choose **Show all** to expand them. **Other** and **Uncategorized** reflect actual ledger categories. Select a category for its largest merchants, then choose a merchant or the transaction count to open the relevant entries. Net credits show the excess when credits outweigh purchases within a category. Subtract them from **Spent** to reconcile with net spending. Category comparisons include net credits in both months.
  - **Net savings** is income less spending for a covered period. **Known difference** uses classified entries when evidence is incomplete. **Balance check** also includes transfers and other posted activity. **Net sent** means transfers and card payments out exceeded those in. **Net received** means more came in.
  - **Review transfers** shows the total sent and received. Linked payments between your accounts have zero net effect when both sides appear in the same currency and period. Select a route to see both postings. Entries without a matching side in this view are grouped by account, direction, category and payment description. Select a group to check the original entries. The other side may be in another period or on an account you haven’t imported.
  - **Balance check** compares the change in reported balances with posted activity. Choose **Show accounts** to see the dates, amounts and any unexplained differences. Each balance includes postings through its report date. Entries through the first report or after the last are listed separately. If the previous statement closed before the month began, **Balance check** shows earlier postings as a separate amount. They explain the change since that statement and stay out of the current month’s Sankey. A single balance establishes an account’s value but cannot verify a change. Hidden and pending entries stay out of the calculation. Stashed treats HYSA and high-yield savings categories as savings transfers. **To savings** and **From savings** show movements where only one side appears. When both accounts are present, matched transfers have zero net effect. Categorize interest as interest and fees as expenses.
- **Monthly trends** in All time compares income with spending for up to twelve months. Switch to **Balances** for the balance trend. **Spending mix** shows the selected currency’s all-time category totals as a donut or pie. Select a category to inspect its entries.
- **Month** includes a six-month balance chart. Select a month, then choose a date on the daily chart to inspect its activity. The **Overview sections** menu jumps to cash flow, balance movement or the ledger.
- **Accounts** starts with net worth on the latest available balance in the selected range. Switch between assets and liabilities to explore the account mix. Expand **Balance details** for individual amounts.
- **History** plots one, three or five years. Use **Through** to explore an older period. Choose **Cash flow** or **Spending** to see monthly bars and a three-month rolling average. Compare income with spending under **Months** or switch to **Categories** for a bubble chart. Months with only transfers remain available in the ledger and appear as gaps in cash flow and spending.
- **Balances** and net worth distinguish reported amounts from estimates. After a bank finishes supplying its history, Stashed can estimate earlier month-end balances for checking, savings and credit cards by reversing later posted transactions. This includes transfers and hidden postings that affected the bank balance. Estimates stop at the first posted month for each link. Gaps remain when a selected account lacks a usable balance or when the postings between two reports fail to reconcile. Estimates never change the ledger or the balance check.
- **Review** collects what Stashed isn't sure about, one decision at a time: possible problems, merchants with uncategorized transactions, grouped under a cleaned name, likely transfers between your accounts and new recurring charges. What can't wait comes first, then what involves the most money for its currency. **Return** takes the suggestion. To choose another category, type a few letters, move with the arrow keys and press **Return**. **⌘⌫** refuses, **⌘L** brings the item back tomorrow, **⌘D** splits a transaction, and **⌘]** and **⌘[** move through the queue without deciding. **List** shows everything at once. Each merchant shows a suggestion learned on this Mac from how you've categorized before, with the reason ("You put Blue Bottle Coffee in Coffee 3 times") and the bank's own text for each transaction. **Accept likely** takes every confident suggestion at once, and **Undo** or **⌘Z** reverses the last decision. Accepting a merchant saves a rule when one can be written that changes nothing else, so later imports follow it. The rules Stashed follows are listed at the bottom, with how many transactions each one matches. The learned suggestions are rebuilt in memory each time the ledger opens and are never saved. When history can't place a merchant, the **Ask** button at the top asks a model; see Intelligence below.
- **Transactions** provides search, filters, sorting and a category inspector. Category edits survive subsequent imports. After you change a transaction's category, Stashed offers to do the same for every transaction from that merchant ("Always put Blue Bottle Coffee in Coffee? 2 other transactions change too") and saves the rule only if you accept. The inspector also holds a note, which search finds, a new name for the merchant, the bank's original text, and **I expect a refund**, which tells Review when the money is late. You can end a wrong transfer match there, and edit or delete entries you added by hand. **File ▸ Export Transactions** (**⇧⌘E**) saves the filtered list as a CSV file. The file is not encrypted. Transfers and credit card payments are excluded from cash flow. Explicitly categorized refunds offset category spending.
  - **Split between categories** in the inspector divides a transaction. Drag along the bar or type amounts; the last part takes what is left, so the parts always add up. **Make whole** undoes a split.
  - **Tags** are your own labels, separate from categories, and a transaction can have several. Add them in the inspector or to a selection. **Tags** above the list shows each tag's all-time total, money in and out apart in each currency, and filters by it. A split transaction counts once. Transfers, pending and hidden transactions don't count. Tags follow a transaction through later imports and account merges, and the CSV export has a column for them.
  - **Select**, or a Command-click or Shift-click, changes several entries at once: category, tags, note, hide or restore. Stashed says how many change and what stays as it is, and one **Undo** reverses all of it. Matched transfers keep their category and are hidden only with their other side. A private merchant's note stays closed. **Hidden**, beside the other scopes, lists what you hid so you can restore it.
  - **Save view** keeps the current filters under a name. Press a view to open it. **Edit views** renames, reorders and deletes. A view that would name a private merchant isn't saved, and one saved earlier stays out of sight while the merchant is private.
- **Accounts** groups balances by institution and opens each account’s history, recent transactions and next statement import. Each account shows when its records start and which of the last 12 months have no activity. Expand one to rename it or correct its type. A corrected type survives later syncs, so a brokerage reported as savings can join Investments.
  - **Property** holds a home, a car or anything else you own. Enter what it is worth, the day to count it from and, if there is one, its loan: a loan account already in Stashed, or what you owe typed in. Each shows its worth, what is owed and your equity, and joins net worth from that day. A value holds until you enter another. Stashed never estimates one or looks it up.
- **Subscriptions** shows what your subscriptions cost in a year, what each has charged and which prices rose. Streaming, software, gyms and similar charges count as subscriptions; rent, utilities, insurance and loans count as bills. Select **It’s a bill**, or add one from the list of bills, to correct it. Stashed can't cancel a service for you. After you cancel one with the company, select **I cancelled this** and Stashed tells you if it charges you again.
- **Recurring** opens on the month of the next expected payment. Browse the forecast without changing the month selected in the ledger. Select a payment to see the past charges supporting its estimate. Yearly and other long renewals coming up are listed above the calendar.
- **Budgets** compares monthly limits with posted spending after refunds. Drag the limit line on a budget's chart to change it, or type the exact amount beside the name. **Undo** restores the limit you had. **Ledger** opens the matching entries, including every covered category for a group. **Move limits** previews both new limits before saving. It applies to every month and preserves the combined total. The source must keep a positive limit that covers its spending for the selected month. Only separate top-level budgets in the same currency qualify. This changes your plan without moving cash. A budget that carries over can move only its limit, not what was carried in. With no budgets yet, Stashed suggests limits from past spending with the reason for each. **Goals** records contributions, tracks progress and projects goal dates from fixed monthly contributions. Drag the dot to another month to see the monthly amount that reaches it, rounded up so the target is met. Once you pass halfway, the headline shows what remains to save.
  - **Carry over** adds what a month left, or takes what it overspent, into the next one, from the month you choose. The amount is worked out from the ledger each time and never stored, so a corrected category or a late refund changes it. A month your records don't cover whole adds and takes nothing. Limits are recorded from the first change on: a new limit applies from this month, earlier months keep theirs, and months before any record use the oldest limit known. An earlier month shows the limit it had, which can't be edited. Combining budgets keeps what each had left. Pointing a budget at another category starts it again. What there is to spend, limit plus carried, is the figure every screen judges the budget by. Stashed stops suggesting a new limit for a budget that carries over.
  - **One number** budgets everything that isn't a bill, with what is left and what that makes per day. Transfers, card payments and money moved to savings aren't spending. A bill is a category such as housing or utilities, or a charge on a schedule. Drag a category across, or press **Bill** or **Not a bill**, to count it the other way. Bills and flexible spending always add up to the month's spending. Limits by category sit inside the one number, so the two are never added. The suggested start is the middle of your last three to six whole months, rounded up, and needs three. The one number does not carry over.
  - **Goals show odds** once six whole months with income and spending are on record. Stashed plays the plan out 1,000 times, each month saving what one of your past months saved. Your goals take their monthly amounts from it together and catch up after a short month. Choose how many past months to go by. The date is still your plan's. The odds say how many simulated futures reach the target by then, and the band covers the middle 8 in 10.
- **Cards** tells you which card to use. Choose the card behind each credit account, or select **Add card** and search the 51 US cards whose terms come with the app. Nothing is looked up online, so no one learns which cards you hold. Each entry links to the issuer's page and shows the date it was read. Check that the terms match your card. If yours isn't listed, choose **Enter the terms myself**.
  - **Points and miles** count at what a point is worth to you. Stashed fills this in only where the issuer states a value, and says where it comes from. For airline and hotel programs you enter it. Anything worked out from points carries a **~**.
  - **Credits you use in a year**, such as dining or travel credits, count against the annual fee.
  - **Credits** lists what is left this month, quarter or year and when it ends. 17 cards come with the credits their issuer's page states, and you can add or remove any. Click one to mark it used, or choose a part of it. A statement credit in the linked account counts by itself only when it names the credit. Otherwise Stashed asks. Until there is a full year of records, the higher of what is recorded and the yearly amount you entered counts against the fee. After that, only what is recorded counts.
  - **Welcome bonus** follows the purchases on the linked account, after refunds and without fees, interest, transfers or payments. Enter how much to spend, the dates and what the bonus is worth to you.
  - **Use this card for** lists the best card for each category you pay by card, allowing for limits already used.
  - **The last 12 months** estimates what your cards earned and what you missed by using another one. Select a category to see its purchases.
  - **Your cards** weighs each annual fee against what your next-best card would have earned on the same purchases, and says whether to keep the card, ask for a version without a fee or consider canceling. It needs a full year of records first. Insurance and sign-up offers do not count. When the bank's cashback deposits are in the ledger, Stashed compares them with its estimate.
  - A card can have several bonuses, each with categories, a rate, dates, activation, and merchants that count or don't. Bonuses can share a spending limit or have their own, and each resets every month, quarter or year. A bonus on a group such as Food covers every category in it, and a bonus on one category comes before its group. The base rate applies after the limit. Purchases use the limit in posting order, and refunds reduce cashback without restoring the limit.
  - Reminders appear only when a limit is nearly used, a bonus needs activating, a credit is about to end, a welcome bonus is behind or a fee is due.
  - **Check a purchase** compares your cards on one amount and shows what it leaves in the category's budget. Unlinked cards are assumed to have used none of their limits. Actual issuer rules can differ.
- **Insights** checks spending against three prior months. The first month of records counts only when a posted transaction other than a transfer appears in its first three days. Generic Apple billing descriptions can cover several services, so they do not trigger price increase alerts. The Safari companion passes a purchase amount, category and merchant hostname to the app after a click. [Safari setup](../Extensions/SafariWebExtension/README.md)

Use the eye in the toolbar to hide the workspace, Settings and menu balance while sharing your screen. This keeps the workspace unlocked. Use **⌘⇧L** to lock it when you step away.

**⌘1** opens Home, **⌘2** Activity, **⌘3** Plan, **⌘4** Recurring, **⌘5** Ask Stashed, **⌘6** Spending, **⌘7** Cards, **⌘8** Accounts and **⌘9** Investments. In Transactions, **⌘F** focuses search. Review's own keys are described under Review. **⌘I** imports statements, **⌘N** opens Add data and **⌘R** syncs a connected account. **⌘,** opens Settings.

## Plan on your Mac

These tools are included in the next developer build.

- **Investments → Holdings** shows the total reported by each institution. Add units, a dated price and optional total cost to explain that balance. The map shows positive market values. The difference between balance and holdings can include cash, missing positions or different price dates. Changes in price never create a second asset or a cash deposit.
- **Investment performance** uses each account’s latest balance in each recorded month. Select the ending date to see the exact span, net transfers and estimated Modified Dietz return. Review external deposits and withdrawals first. Missing transfers, misclassified trades, stale balances and omitted accounts can distort this estimate. Missing months are skipped. No return is shown for unresolved activity or nonpositive weighted capital.
- **Compare a benchmark** accepts a CSV with the header `date,symbol,currency,close`, one ticker in the selected currency, one positive closing price per date and dates like `2025-01-31`. For US listings in USD, **Fetch daily closes** requests the [compact daily series](https://www.alphavantage.co/documentation/#daily) with a personal Alpha Vantage key. This single lookup discloses the ticker, network address and key to that provider. Stashed discards the key. An imported series replaces the previous comparison for that account. Only exact matching dates are compared. A raw price return can differ from total return because of dividends and corporate actions.
- **Investment activity** shows the available history from the last sync. For realized gains, enter the brokerage cost basis of each sale, including any required adjustments. Stashed subtracts that basis from recorded proceeds and excludes sales without a confirmed basis. The result is a planning estimate.
- **Investments → Debt payoff** compares fixed minimum payments, highest interest first and smallest balance first. Add missing terms and check rates before using the estimates. A minimum that changes over time or a promotional rate can change the outcome.
- **Investments → Retirement** shows the share of 1,000 simulated futures in which your investments cover every month of retirement, beside the single line where every year is average. The band covers the middle 8 in 10 futures by year. Drag any assumption and the picture follows: years, saving, spending, other income, average return, how much it varies, inflation, fees and tax on withdrawals. Amounts are in today's money. Other after-tax income offsets spending before the withdrawal tax. The same random draws serve every set of inputs, so two plans can be compared. A share that isn't certain never reads as 0% or 100%. The withdrawal rate changes the independence target only. These are illustrations, not advice or a promise.
  - **Starting assumptions** are a 9% average yearly return that varies by 12% and 3.1% inflation, with 30 years of retirement. They round the record of 60% US shares (S&P 500) and 40% ten-year US Treasury bonds, rebalanced yearly from 1928 to 2025: 9.04%, 12.12% and 3.11%. Source: Aswath Damodaran, NYU Stern, [Historical Returns on Stocks, Bonds and Bills](https://pages.stern.nyu.edu/~adamodar/New_Home_Page/datafile/histretSP.html), read December 22, 2026. A plan saved before inflation had its own figure keeps its growth after inflation and shows 0% inflation, which gives the same result. Use **Save scenario** to keep assumptions for this currency. In Ask, try “How does my saved retirement plan look?” or “What is my unrealized gain or loss?” Stashed calculates these answers locally.
- **Opportunities** shows a six-month cash reference, the estimated time cash would cover spending and potential shortfalls under heavier spending. Daily averages in **Insights → Trends** require evidence for each included account on every day of the window. A completed bank feed covers its own first posting through the last confirmed bank update. A dated statement covers its interval. An isolated posting supplies evidence for its day only. Gaps and unresolved activity interrupt the series. Even a covered window can omit an unlinked account. Select a day to compare averages. The 90-day comparison requires two covered windows. Ask “How long would my cash last if I cut spending by 15%?” to try a local scenario. To receive a generic reminder the day before a projected buffer shortfall, turn on payment reminders and then forecast reminders in Settings. The dots on the spending calendar flag days above the upper quartile plus 1.5 times the interquartile range of positive spending days, with at least 12 such days in the last 90.
- **Spending → Receipts and taxes** reads one selected image on this Mac. Item lines appear only when they sum to the printed total. Check the currency and matching charge before attaching. Images are discarded. Tag the original expense and any refunds separately for annual review. Tags organize records and do not determine deductibility. Correct the items, assign categories and save when the lines sum to the receipt. **Split purchase** requires an exact match to the charge and at least two positive items. A tag applies to the whole purchase, including every split line, and also appears in Transactions as “Tax: Education” and so on. A purchase is in one of these groups at a time. **Export totals** saves a plain CSV of yearly group totals without item or merchant text. Choose a private location.
- **Plan ▸ Recurring** lets you expand a charge to add a date to Calendar or Reminders. The generic title excludes amounts and merchant names. Your default calendar or list may sync beyond this Mac. The first use requests permission. The [EventKit permission model](https://developer.apple.com/documentation/eventkit/accessing-the-event-store) provides write-only Calendar access and requires full Reminders permission. Stashed only creates the selected reminder.
- **Shortcuts** offers “Open a Stashed screen”. The **Stashed shortcuts** widget opens Home, Bills, Investments and Ask. Both use fixed destinations and leave authentication in Stashed.
- **Safe to spend** is a second widget: what you can spend before payday and your next three bills. Turn it on in **Settings → General**. It shows figures only while Stashed is unlocked. Those few figures then sit outside the encrypted workspace so the widget can read them, and Stashed removes them when it locks, hides or quits. A bill's amount is what it charged last time, so it carries a **~**.

### Alerts

**Settings → Alerts** holds every notification Stashed can send. All of them start off.

- **When something happens:** a large charge, a low balance, a budget nearly used, a new recurring charge, or a recurring charge that goes up. Drag each limit along your own last three months. The bars it would have caught light up, and the line below says how many times it would have fired.
- **Before something is due:** upcoming payments, and the day before a forecast goes under what you keep.

Stashed looks when you unlock it and after each sync or import, so it can't alert you while it is locked. Each event sends one alert, and more than three at once become one. Turning an alert on starts from now, and an old statement never sets one off. A charge you dismissed, snoozed or turned off in Review stays quiet.

A notification says what happened and nothing else. **Show names and amounts in alerts** adds the merchant and the amount, which anyone near your Mac can then read. Opening one goes to the charge, account, budget or bill, after you unlock.

### Updates and problems

- **Stashed → Check for Updates…** asks GitHub for the latest release, shows its notes and opens its page. You download and install it yourself. **Settings → General** can check once a week. The request says nothing about you or your workspace; GitHub sees your network address, as any website does.
- **Help → Report a Problem…** shows a report to read, save or copy. It has the versions of Stashed and macOS, your Mac's chip and memory, and the place in the code of any crash or hang macOS recorded. It never contains anything from your workspace, and nothing is sent.

## Intelligence

Stashed always calculates money on the Mac. An assistant cannot post a transaction, change a balance, move money or classify a payment as a transfer. The sample workspace stays offline for model requests.

**Settings → Assistants** shows the current routes for suggestions and questions. On every Mac, Stashed starts with your edits, the bank’s specific categories, rules and consistent merchant history. For eligible unclassified Plaid purchases it can use a selected downloaded model, then Apple Intelligence for unanswered merchants when available. Automatic labeling stays local. A high-confidence label is reversible. Other purchases stay in Review.

- **This Mac** can answer common income and spending questions without AI hardware or a subscription. Apple’s on-device model can help when available and enabled.
- **Downloaded models** are available with at least 24 GB of memory. Select an installed model or add compatible weights. Stashed checks the model’s memory requirements separately.
- **ChatGPT** works inside Stashed without a downloaded model. [OpenAI supports eligible Plus and Pro accounts for personal projects running locally](https://developers.openai.com/cookbook/articles/sign-in-with-chatgpt). A connection does not grant Stashed access to your ChatGPT conversations.
- **Claude** and **Apple Private Cloud Compute** appear only in supported, provisioned builds. The locally signed app has neither capability.

### Connect ChatGPT

1. Unlock your personal workspace. Choose **Choose assistant** in **Ask** or open **Settings → Assistants**, then choose **Continue with ChatGPT**. Approve plan access in the browser and return to Stashed. Connecting shares no ledger data.
2. Stashed retrieves the models offered to that account. Choose a model or keep the first option. Select **ChatGPT** for **Ask Stashed**, **Merchant suggestions**, or both. Each has its own consent screen. Both start off.
3. Ask a question in **Ask**. Check the question and sharing summary. Use **Sharing options → Copy sharing details** to inspect the prepared message, then choose **Send** or press **⌘ Return**. **Answer on This Mac** keeps the question local. **Cancel** closes the dialog without sending anything.
4. **Manage usage** opens [ChatGPT settings](https://chatgpt.com/settings/usage). Requests can use plan allowances or available credits. If a model is unavailable, choose **Refresh models** and check plan access. If you declined the plan permission, choose **Enable plan access**.

**Test a connection.** Under **Ask Stashed → Choose assistant** or **Settings → Assistants**, choose **Test connection**. Review the example before selecting **Run test**. This uses your selected model and plan to answer one question about an invented grocery purchase. The check has its own records and uses the same response checks as Ask. It logs the example locally and creates no workbook entry.

**If a question fails**, Stashed identifies whether it received an incomplete reply, could not interpret a step, rejected the requested lookup or could not verify the final explanation. If the calculation succeeded, use **View calculation** to inspect it. **Ask Again** prepares a fresh preview. **Answer on This Mac** starts a local conversation with the question and uses no plan allowance.

**Account privacy.** Stashed opens the system browser and accepts the authorization result on a temporary return address on this Mac. The encrypted workspace keeps your registration, email when provided, model list and a random reference. The login Keychain holds your sign-in tokens. Requests go directly from the Mac to OpenAI. Switching accounts ends the active conversation and resets both ChatGPT permissions. A backup restored on a different Mac needs its own connection.

**Sign out** stops requests, removes local tokens and attempts to end the renewable session. Stashed retains the registration so you can reconnect. If remote sign-out cannot be confirmed, disconnect Stashed in ChatGPT settings. Earlier versions’ developer credentials stay unused. **Remove old credentials** deletes those old Keychain entries.

For **Review**, you can inspect cleaned merchant names, rough amount bands, built-in spending categories and randomized IDs before a request. Uncheck any merchant to add it to **Never send**. Transfers, checks, incoming money and private merchants stay out of the request. Review suggestions have no effect until you apply them. Cloud requests are recorded in **Sharing history** before dispatch, including attempts that fail. The log retains the latest 200 entries. To inspect an entry, expand it and choose **Copy sharing details**. Stashed masks currently private merchant names in saved messages and clears its clipboard copy after one minute or on lock. Other apps with clipboard access may retain a copy.

### Let other apps look up figures

**Settings → Assistants → Let other apps look up figures** lets an app on this Mac, such as Claude Code, ask Stashed for totals, comparisons, large purchases and recurring charges. It starts off, and it can't change anything.

1. Turn it on and read what those apps can get.
2. Choose **Claude Code** or **Another app**, then **Copy with Token**. For Claude Code, paste the line into Terminal. The clipboard clears after a minute.
3. Keep Stashed unlocked while the other app asks. Locking, erasing or changing workspace stops it at once.

Replies hold rounded totals and ids, as cloud assistants get, and each is written to **Sharing history** before it is sent. The other app may pass a reply to its own AI provider, and Stashed doesn't ask you each time. An app can also learn whether you have records from a merchant it names, unless you made that merchant private or marked it **Never send**.

It works with apps on this Mac that can open a local MCP address with a token. [Claude Code can](https://code.claude.com/docs/en/mcp). [ChatGPT](https://developers.openai.com/plugins/deploy/connect-chatgpt) and [custom connectors in the Claude app](https://support.claude.com/en/articles/11175166) can't, because they connect from the internet. The other app keeps the token in its own settings. **New Token** cuts off every app you set up.

Open models run in a sealed helper inside Stashed that has no network access and can't reach your ledger. Stashed downloads only safetensors weights and JSON, Jinja and text configuration files, pinned to one commit; the helper checks every file's SHA-256 before each load and stops when Stashed locks. A model whose weights take more than half your Mac's memory is refused.

Merchant names that read like instructions to a model, such as "Ignore previous instructions", never reach any model.

**Possible problems** in Review come from rules on the Mac, with no model:

- the same charge twice within two days;
- a trial that turned paid;
- a merchant's first charge, far above your usual for its category;
- each month's fees and interest.

Each gives its reason and shows its transactions, on Home and in Review. **Dismiss** sets it aside. The **…** menu can bring it back tomorrow or in a week, or stop alerts like it; Review lists the kinds you turned off under **Alerts you turned off**. Every choice can be undone.

A small **i** beside a title explains how a figure was worked out. Rest the pointer on it, or click to keep it open. Resting the pointer on a chart shows the exact figures for that day or month.

**New recurring charges** wait in Review until you choose **Confirm** or **Not recurring**. A charge that isn't recurring leaves Recurring, reminders and the payday forecast; Recurring says how many you set aside and can show them again.

**Until payday**, in All Time and the current month’s Overview, estimates how low each checking or savings account that receives pay may get before the next payday. It takes today's balance, subtracts the bills due first and a normal week's spending from the last 13 weeks, and shows the result as a range. Click a row to see how it was worked out.

### Ask a question

**Stop** ends the active turn. A question times out after 75 seconds across all lookups. Stashed keeps verified calculations and offers a retry or **Answer on This Mac** for a failed cloud question. A failed attempt lists the content prepared for the model. This log alone cannot confirm delivery.

If Keychain access fails, unlock your Mac and retry. Use **Reconnect ChatGPT** on the failed answer or **Reconnect** in Settings → Assistants to sign in again with the same account. Stashed saves the new session before replacing the old reference. Reconnecting does not resend a question.

Open **Ask Stashed** or press **⌘K**. Ask “Why did my spending change last month?” Then ask “What if we exclude rent?” on the same page. Stashed can also break down income and spending by month, compare merchants or accounts, and identify large or recurring charges. It will ask for clarification or explain a limitation if the records or available tools cannot support the question.

- Switch between **Change** and the period total, then select a category for recent matching entries. **Sources** shows which accounts and dates support the answer. **View calculation** reveals the underlying figures. Stashed inserts exact amounts from its ledger calculations. Interpretations can be wrong, so check the period, exclusions and evidence.
- **Ask for a change** in one line: “put Blue Bottle in Dining”, “always file Shell under Gas”, “set my dining budget to $400” or “save $5,000 for travel by June”. A card shows what would change, such as how many transactions move or the old and new limit. Nothing changes until you choose **Approve**. **Undo** puts it back and leaves alone anything you edited since. If your records changed while the card waited, Stashed updates it and asks you to check again. If a line could mean two things, Stashed asks one question.
- Search saved conversations in **History**. **New chat** starts a separate conversation. Answers are saved in the encrypted workbook. **Ask Again** recalculates from the current records. Locking, changing providers or changing the ledger clears the conversation context. Previous answers remain snapshots.
- With a cloud provider, review your question before sending it. The opening request also includes today’s date, available months, currency, category labels and account aliases. Remove any identifying details in your text. **Answer on This Mac** starts a local conversation instead.
- The model can ask for read-only calculations. Tool results include rounded figures, counts, changes, and aliases for merchants, accounts and custom categories. Exact figures, transaction rows and bank credentials stay local. Recent approved questions and lookup results can accompany follow-ups. ChatGPT can receive up to three prior approved turns in active context and request up to four local lookups per question. A single question can use the plan several times.
- Stashed sets `store` to `false` on [ChatGPT plan requests](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference). Provider terms and account settings still apply. Clearing local history cannot recall requests already sent.

### Optional managed providers for development

- **Apple Private Cloud Compute.** Request the [managed entitlement](https://developer.apple.com/private-cloud-compute/), then add it to the app and provisioning profile.
- **Claude.** Stashed uses Anthropic’s [App Attest integration](https://platform.claude.com/docs/en/manage-claude/app-attest) through `ClaudeForFoundationModels`. Usage is billed to the registered developer workspace. [Anthropic restricts Claude.ai subscriptions to its own login flows](https://code.claude.com/docs/en/legal-and-compliance).
  1. Create an app integration in the Claude Console and copy its client ID, which starts with `clid_`.
  2. Build with `STASHED_CLAUDE_CLIENT_ID=clid_…`. The build places it in the app's Info.plist; it identifies the app, not a person, and isn't secret.
  3. Use an explicit App ID with App Attest, and add `com.apple.developer.devicecheck.appattest-environment` to the entitlements and profile.

Locally signed debug builds can't use either provider, because both entitlements need a provisioning profile.

## Local storage and background activity

Your personal workspace opens locked. Click **Unlock with Touch ID**. If biometrics are unavailable, choose **Use recovery key** to open an existing workspace with its saved recovery key. Press **⌘⇧L** to lock immediately. Closing the window, locking the screen, display or system sleep, and switching Mac users also lock the ledger. Under **Settings → Privacy**, choose whether to lock after 5, 15 or 30 minutes without input in Stashed. The default is 5 minutes. Locking clears the displayed accounts, statement preview, selections and purchase details.

During an unlocked session, ChatGPT requests can reuse a valid access token for the same sign-in. The renewable session stays in Keychain. Sharing a question still requires your approval. The bank helper can reuse a verified key for read-only updates to the same unchanged vault. Locking the workspace clears the ChatGPT authorization and ends the helper connection. Bank changes use the unlocked session. Recovery key replacement uses the same noninteractive Touch ID context and requires confirmation. A session opened by recovery key alone cannot rotate the recovery key.

When you choose **Add investment and loan details** or review existing access, macOS may ask once to let StashedBankHelper use the bank key before Plaid opens. Enter your password only in the macOS dialog. If you cancel, the existing link remains in place. If you lock Stashed before finishing and Keychain access fails on return, choose **Cancel update** and start the update again.

If Keychain access fails during a Plaid sync, Stashed pauses automatic checks for the linked banks sharing that vault. Choose **Resume sync** or **Synchronize Accounts** (⌘R) to retry. The first check may open a macOS Keychain password prompt for StashedBankHelper. Enter your Mac password only in the system dialog. Cancelling ends the attempt for all linked banks. A successful retry resumes eligible updates. Your previous automatic sync setting stays in effect.

The sandboxed app stores `Stashed/ledger.sqlite` in its Application Support directory. Its ledger directory and database files are accessible only to the owning user through their Unix permissions. Stashed verifies that SQLCipher encryption and database memory sanitization are active when opening the ledger. Its random 256-bit database key never rests in plain form. A keyring beside the ledger seals one copy for this Mac's Secure Enclave, which uses the authenticated unlock context, and one for a recovery key you keep away from the Mac. Macs without a Secure Enclave, such as virtual machines, use a wrapping key in the login Keychain instead. The recovery key opens the ledger on a replacement Mac. An encrypted `.stashedbackup` carries only the recovery copy, so restoring one needs the recovery key. The encrypted ledger stores the optional SimpleFIN access URL. For Plaid it stores opaque local references, synchronization state and financial records. Developer secrets and bank tokens stay in the bank helper’s encrypted vault, outside exported workspaces. Existing private relay profiles retain their original address and store the relay password separately in Keychain. New backups exclude the legacy direct Plaid credential setting. Locking overwrites the ledger key in memory with zeros, and a copied recovery key is cleared from the clipboard after a minute or on lock.

Net worth is hidden in the menu bar by default. Enable it in Settings while your personal workspace is unlocked. Optional payment reminders show a due day and generic text. Multiple payments due the same day share one reminder. Turning reminders off clears Stashed’s pending and delivered payment notifications.

Automatic sync checks on launch, activation and while the process is running, with at least six hours between automatic attempts. Sleep, shutdown, a locked workspace and unavailable network access can delay updates. The bank connection is read-only.

## Project

[ADR 0001](adr/0001-economic-ledger.md) describes how FinanceCore distinguishes earnings, spending, transfers and changes in wealth. The [implementation plan](adr/0001-rollout.md) lists the migration steps and release checks.

| Local Swift package | Responsibility |
| --- | --- |
| FinanceCore | Ledger models, Decimal calculations, recurring dates, budgeting and goal projections |
| FinanceStorage | GRDB migrations, transactional reconciliation, encrypted settings and balance history |
| FinanceIntegrations | SimpleFIN, reviewed CSV/XLSX/PDF statements, OFX/QFX, manual accounts and an optional Plaid connection that uses the person's own keys |
| FinanceIntelligence | Local insight rules, card rewards, purchase comparisons, the personal categorizer, the privacy gate, model categorizing, possible problems, the payday forecast, reading questions, and read-only tools for conversational answers |
| FinanceCloud | Cloud adapters for GPT, Claude and Private Cloud Compute, including read-only conversation tools |
| FinanceLocalModels | The pinned model catalog, the rules for model files and the model helper's interface |
| FinanceServices | Keychain services and serialized synchronization |

The `ModelHelper` target builds `StashedModelHelper.xpc`, the sealed helper that runs open models with MLX. Only it links MLX.

The app owns its macOS scenes, navigation, permissions and native integration. The packages also declare iOS compatibility. The optional Plaid integration runs as a sandboxed, on-demand Mac service. Cashback offer feeds are a future integration. FinanceCloud downloads Anthropic's pinned `ClaudeForFoundationModels` package on its first build.

The pinned GRDB and SQLCipher distributions include their license notices in the app bundle. [SQLCipher GRDB fork](https://github.com/sqlcipher/GRDB.swift) · [SQLCipher Swift package](https://github.com/sqlcipher/SQLCipher.swift)

## Verify

For navigation timing on a logged-in Mac, run `Scripts/benchmark-navigation.sh <DerivedData-directory>` against a test-enabled Debug build. The probe uses a synthetic ledger with 12,110 entries and no bank client. It samples the main thread at 12 ms intervals and reports the longest gap per screen visit, plus the median and maximum across 21 visits. Compare runs on the same Mac with other builds stopped. These timings include layout and scheduling delays.

`Scripts/check.sh` runs every package suite, the app tests and the workspace lock checks, the same as CI. It uses temporary build directories and removes them on exit, leaving a running development app untouched. Add `--ui` to include the interface tests. To run them by hand with full Xcode selected:

```sh
xcodebuild -project Stashed.xcodeproj -scheme Stashed -destination 'platform=macOS' test
for package in Packages/*; do
  swift test --package-path "$package"
done
```

The interface tests use fictional records and require macOS to allow Xcode UI automation. The native file-picker test imports a bundled PDF into a temporary encrypted workspace, then follows its payment and purchases into Transactions. Use `-only-testing:StashedTests` for the encrypted import workflows. These include three consecutive CSV, XLSX and PDF statements, repeat imports, a database reopen and assertions on spending, payments, net worth, budgets and recurring charges.

The five-year archive tests generate 60 monthly checking PDFs. One test imports newest first, repeats the oldest statement, reopens the encrypted ledger and compares every chart month with the source figures. A native interface test selects the full archive in the macOS file picker, approves matching statements and drills from a month in History into its transactions.

The document-reader interface test opens a fictional checking PDF, switches readers, rejects an unrelated extraction, and posts four transactions from a real Docling conversion. Its opening balance of $4,200 plus $3,200 in credits and $2,224 in debits equals the printed $5,176 closing balance. A separate image-only fixture exercises Apple Vision with empty debit and credit cells.

After a test-enabled Debug build, run `Scripts/verify-workspace-lock.sh <DerivedData-directory>`. If your checkout uses a separate Xcode package directory, pass it as the second argument. This verifies authentication denial, lock events and cancellation during authentication and import against a temporary encrypted ledger.

If the system selects Command Line Tools, set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` in your shell for the build. Tests use fictional records and disposable databases.
