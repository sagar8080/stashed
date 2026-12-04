# Stashed guide

How to build, use and verify Stashed. For what the product is and where it's headed, see the [README](../README.md).

Stashed is a native, local-first personal finance app for macOS 27 and later. It opens with a fictional November 2026 workspace. Its separate personal workspace stores accounts, posted transactions, balance history, category edits, budgets, goals, and reward rules in a SQLCipher-encrypted database.

## Run

Open **Stashed.xcodeproj**, select **Stashed** and **My Mac**, then press **⌘R**. Use Xcode 27 with the macOS 27 SDK or newer. Stashed runs on macOS 27 and later, on Apple silicon. The first build downloads the pinned packages, including MLX for the model helper, which also needs Xcode's Metal Toolchain: run `xcodebuild -downloadComponent MetalToolchain` once. The Run configuration signs the app and its Safari extension locally. The Release configuration uses automatic Apple signing. Select your development team for the app and extension before archiving a hardened build.

To build a local app for Apple silicon and Intel Macs from the command line, run the following command.

```sh
xcodebuild -project Stashed.xcodeproj -scheme Stashed -configuration Debug \
  -destination 'generic/platform=macOS' -derivedDataPath build/DerivedData \
  ONLY_ACTIVE_ARCH=NO build
```

The resulting bundle is `build/DerivedData/Build/Products/Debug/Stashed.app`.

For a hardened Release on your Mac, set `STASHED_TEAM_ID` to the team of your Apple Development certificate and build the app and its embedded components together.

```sh
xcodebuild -project Stashed.xcodeproj -scheme Stashed -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build/DerivedData \
  DEVELOPMENT_TEAM="$STASHED_TEAM_ID" CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="Apple Development" ONLY_ACTIVE_ARCH=NO build
```

The hardened app and its embedded components use the same signing identity. After copying the finished bundle, verify its signature and test it from a logged-in macOS desktop.

```sh
xcrun swift Scripts/verify-release.swift build/Stashed.app
xcrun swift Scripts/verify-launch.swift build/Stashed.app
```

The release check validates the signature, Hardened Runtime and allowed entitlements on both architectures for the app, SQLCipher and the Safari extension. The launch test opens a separate instance with sample data, checks for a visible workspace window, and verifies that the instance responds to Quit.

## Bring in your data

Choose **Add data** in the workspace toolbar, or drop your statement files into the window.

- **SimpleFIN** opens the Bridge setup page and accepts a single-use token. The app saves the resulting access URL in Keychain. The first synchronization requests up to 89 days of posted history, subject to each institution's availability. Subsequent requests overlap the previous sync by five days to pick up late postings. Long gaps backfill in batches. Settings includes manual sync and disconnect controls. [SimpleFIN protocol](https://www.simplefin.org/protocol.html)
- **Statement** accepts PDF, CSV, Excel workbooks (`.xlsx`), OFX and OFX-based QFX up to 64 MiB per file. Stashed asks you to unlock your personal workspace before reading a statement. PDF tables are read locally, with on-device OCR for scanned pages. Workbook expansion, PDF rendering and import rows have additional limits. For an older Excel `.xls` file, export a copy as `.xlsx` or CSV. Excel imports expect a single populated transaction sheet. Imports read day-first and month-first dates, written month names, comma or point decimals, currency symbols and column headers in English, German, French, Spanish, Italian, Dutch and Portuguese. When a file leaves the date order or decimal mark ambiguous, Stashed follows your Mac's region and says so in the review.
- **Review and post** shows the transactions and their signed amounts. Use the purchase-sign control for exports with a single amount column. Separate debit/credit columns carry their own direction. Confirm the destination account, closing date and signed balance. Credit card debt is negative. PDF imports can prefill these from the statement. The importer flags unreadable postings and conflicting printed totals for review. Reuse the same account for later statements.
- **Manual** records an asset or liability with its observed balance. Enter debt as a negative amount.

### Import several years of PDF statements

1. Unlock your personal workspace and press **⌘I**. Choose the monthly PDFs or drag them into Stashed together. Each PDF should contain one statement for one account.
2. Review the first file’s transactions, destination account, closing date and signed balance. For files from the same account, select **Use this account for the remaining files**. **Import and continue** posts the current file.
3. For eligible files, **Import matching PDFs** lets you confirm the destination for the batch. Stashed checks each PDF’s printed account suffix, account type, currency and closing date, and reconciles the postings against the printed opening and closing balances. A scan, a mismatch or missing evidence pauses automatic import for review. You can skip a file and return to it from the summary.
4. Choose **View history** to explore the posted records. Reimporting the same statement into the same account reconciles existing postings. The file list is cleared when you close the sheet or lock the workspace; posted transactions stay in the encrypted ledger.

Stashed reads common bank and card layouts, including supported debit, credit and running-balance columns. PDF section headings and on-device text recognition still expect English. An unreadable or ambiguous PDF may require the bank’s CSV or Excel export. For a password-protected PDF, unlock and export a readable copy locally before importing it.

### Read a difficult PDF

Open the original PDF in the unlocked statement importer. If the default reader mixes columns or misses rows, open **PDF reader** and choose **Recognize table layout on this Mac**. Apple Vision reads the page images and looks for rows and columns, including empty debit or credit cells. It runs on-device without additional setup. [Apple document recognition](https://developer.apple.com/documentation/vision/recognizedocumentsrequest)

For a second reading, use **PDF reader → Show Docling converter and guide in Finder**. Double-click **Convert Statements.command**, select your PDFs, and choose a private output folder. The optional converter needs a local model installation once per Mac. It writes a separate `.stashed-extract` for each PDF. Choose **PDF reader → Choose Docling extraction…** while reviewing the corresponding original. Stashed checks that both files match and shows the extracted transactions with their page and row references. The extracts contain plaintext financial information. Delete them when you finish reviewing. [Local Docling setup and conversion](../Tools/Docling/README.md)

Check money in, money out, the account and the closing balance before posting. When the PDF includes opening and closing balances, the review tells you whether the extracted amounts reconcile. Both table readers require individual review. Posted transactions appear in the ledger and History, including statements from earlier years.

A CSV can contain the following columns, separated by commas, semicolons or tabs. Dates can be YYYY-MM-DD, M/D/YYYY, D/M/YYYY or written out, such as 3 Nov 2026. The parser accepts **description** as an alternative to **merchant**.

```csv
date,merchant,amount,category,id
2026-11-02,Example Payroll,3200.00,Income,pay-1102
2026-11-03,Example Market,-54.27,Groceries,tx-1103
```

Import each real account through one source to keep the ledger consistent. Account and transaction identifiers are scoped to their source. Use the workspace switcher at the top of the sidebar to return to the fictional ledger. Changes there last for the current app session.

## Use the ledger

- **Overview** traces income into spending and savings. Select a ribbon or its label to inspect a category, then choose **See transactions** to open its ledger entries. Savings and drawdown open the underlying cash-flow entries. Refund credits and income reversals have distinct flows when they affect the period.
- **Balance movement** compares six months of opening and closing net worth with the range of reported daily closes. Select a month, then choose a date or scrub its daily chart to inspect the activity. Personal balances come from dated account reports. Missing observations and carried-forward values are identified in the daily detail.
- Use the month title or arrows to browse history. The currency picker keeps amounts in their original currency. The **Overview sections** menu jumps to cash flow, balance movement or the ledger.
- **History** plots one, three or five years ending at the latest observed record. Use **Through** to explore an older archive. **Cash flow** compares income with spending, **Spending** shows monthly costs after categorized refunds, and **Balances** shows reported amounts. Choose a month for its dollar amounts, largest spending changes and underlying ledger entries. The coverage grid distinguishes posted transactions, balance-only months and months with no records.
- **Review** collects what Stashed isn't sure about: merchants with uncategorized transactions, grouped under a cleaned name, and likely transfers between your accounts. Each merchant shows a suggestion learned on this Mac from how you've categorized before, with the reason ("You put Blue Bottle Coffee in Coffee 3 times") and the bank's own text for each transaction. Accept it, choose another category or leave the merchant uncategorized. **Accept likely** takes every confident suggestion at once, and **Undo** or **⌘Z** reverses the last decision. Accepting a merchant saves a rule when one can be written that changes nothing else, so later imports follow it. The rules Stashed follows are listed at the bottom, with how many transactions each one matches. The learned suggestions are rebuilt in memory each time the ledger opens and are never saved. When history can't place a merchant, the **Ask** button above the list asks a model; see Intelligence below.
- **Transactions** provides search, filters, sorting and a category inspector. Category edits survive subsequent imports. After you change a transaction's category, Stashed offers to do the same for every transaction from that merchant ("Always put Blue Bottle Coffee in Coffee? 2 other transactions change too") and saves the rule only if you accept. Transfers and credit card payments are excluded from cash flow. Explicitly categorized refunds offset category spending.
- **Accounts** groups balances by institution and opens each account’s history, recent transactions and next statement import. **Net Worth** charts dated balance reports. Select a month to inspect its balance sheet and jump into the ledger. **Recurring** builds a calendar of expected payments and shows the past charges supporting each estimate.
- **Budgets** compares monthly limits with posted spending after refunds. Open a category to see the transactions behind the total. **Savings** records contributions, tracks funded amounts and projects goal dates from fixed monthly contributions.
- **Credit Cards** records the cashback terms of cards you own. Link a reward program to a ledger account to include it in card insights. **Shopping** compares the cashback on a purchase and checks its category budget.
- **Insights** evaluates deterministic rules locally. The Safari companion passes a purchase amount, category and merchant hostname to the app after a click. [Safari setup](../Extensions/SafariWebExtension/README.md)

**⌘1–⌘8** opens the finance sections. **⌘2** opens Review and **⌘8** opens History. **⌘I** imports statements, **⌘N** opens Add data and **⌘R** syncs a connected account. **⌘,** opens Settings.

## Intelligence

Review can ask a model about merchants your history can't place. Its answers are suggestions labelled with the model's name; nothing changes until you accept one. Each merchant is asked about once, and the answers are kept in the encrypted ledger. **Settings › Intelligence** shows which model this Mac uses.

- **Apple's on-device model** is used when Apple Intelligence is on. Nothing leaves the Mac.
- **Macs with 24 GB of memory or more** can run an open model. In **Model on this Mac**, download one of the tested models, or choose **Other Model…** for an MLX model from Hugging Face or a folder. Until you choose one, Stashed uses Apple's on-device model.
- **Macs with less memory** can turn on **Cloud help** with Apple Private Cloud Compute or Claude. It's off by default, and turning it on shows what is and isn't sent.

Before each cloud request, Stashed shows the cleaned merchant names and amount bands it will send, the merchants it keeps on the Mac and why, and the exact request. Uncheck a merchant to keep it on the Mac; it joins the **Never send** list. Money coming in, payments to people, checks, transfers, income, card and loan payments, and names that look like a person's never leave. **Sent to the Cloud…** lists every request as it left.

Open models run in a sealed helper inside Stashed that has no network access and can't reach your ledger. Stashed downloads only safetensors weights and JSON, Jinja and text configuration files, pinned to one commit; the helper checks every file's SHA-256 before each load and stops when Stashed locks. A model whose weights take more than half your Mac's memory is refused.

Merchant names that read like instructions to a model, such as "Ignore previous instructions", never reach any model.

**Possible problems** in Review come from rules on the Mac, with no model:

- the same charge twice within two days;
- a trial that turned paid;
- a merchant's first charge, far above your usual for its category;
- each month's fees and interest.

Each says why and shows its transactions. **Not a problem** sets it aside.

**New recurring charges** wait in Review until you choose **Confirm** or **Not recurring**. A charge that isn't recurring leaves Recurring, reminders and the payday forecast; Recurring says how many you set aside and can show them again.

**Until payday**, on the current month's Overview, estimates how low each checking or savings account that receives pay may get before the next payday. It takes today's balance, subtracts the bills due first and a normal week's spending from the last 13 weeks, and shows the result as a range. Click a row to see how it was worked out.

**Workbook** is where you ask about your money, in questions such as "How much did I spend on coffee since September?". Open it from the sidebar, press **⌘K** or click **Ask** in the toolbar. The question field sits at the foot of the page.

- Each question is kept on its page with its answer and the working behind it: how it was read, a table of the exact figures, bars for a month-by-month breakdown, and the transactions behind it. Pages are saved in your encrypted ledger.
- **New Page** starts another page, like a sheet in a workbook. Rename or delete a page from the **…** menu beside it, or by right-clicking its tab. Each answer's **…** menu copies or deletes it.
- An empty page suggests questions built from your own ledger.
- The model for this Mac only reads the question into a search. The search shows as chips you can change or remove, and the answer follows at once.
- Stashed runs the search and writes the answer from your ledger, so it stays current as your ledger changes. The model never sees a transaction.
- With Cloud help, names, email and web addresses and long numbers are removed from the question, and accounts go as aliases. You see the request before it leaves, and it's logged with the rest.
- Without a model, Ask searches for the words you type.

**Answer questions with Claude**, in **Settings › Intelligence**, makes each workbook page a conversation with Claude on any Mac. Claude can compare months, give averages and explain what changed, and you can ask follow-up questions on the same page.

- Claude looks figures up with tools that run on your Mac. They send rounded totals by month, merchants as ids such as "M4 (Dining)" and accounts as "A2 (credit card)". Claude never sees a merchant's name, a date, an exact amount, a balance or an account's name.
- Stashed writes the exact figures and names into Claude's answer, and shows each lookup underneath as a table of exact figures. A sentence with a figure Stashed didn't supply is left out.
- Claude's answer keeps the figures from when it answered. **Ask Again**, in the answer's **…** menu, asks it again with your ledger as it is now.
- You see each question before it's sent, unless you turn that off. **What was sent to Claude**, under each answer, lists every message exactly as it left, and everything is in **Sent to the Cloud…**.
- It needs the Claude setup below.

### Set up the cloud providers

Both providers need setup before they work in a signed build. Without it, Settings shows them as unavailable. Claude's setup also turns on **Answer questions with Claude**.

- **Apple Private Cloud Compute.** Request the entitlement at [developer.apple.com/private-cloud-compute](https://developer.apple.com/private-cloud-compute), then add it to `Config/Stashed.entitlements` and the provisioning profile.
- **Claude.** Stashed uses Anthropic's `ClaudeForFoundationModels` with App Attest, so the app holds no API key and needs no server.
  1. Create an app integration in the Claude Console and copy its client ID, which starts with `clid_`.
  2. Build with `STASHED_CLAUDE_CLIENT_ID=clid_…`. The build places it in the app's Info.plist; it identifies the app, not a person, and isn't secret.
  3. Use an explicit App ID with App Attest, and add `com.apple.developer.devicecheck.appattest-environment` to the entitlements and profile.

Locally signed debug builds can't use either provider, because both entitlements need a provisioning profile.

## Local storage and background activity

Your personal workspace opens locked. Click **Unlock workspace** and authenticate with macOS. Press **⌘⇧L** to lock immediately. Closing the workspace window, locking the screen, display or system sleep, switching away from the Mac user session, and five minutes without input in Stashed also lock the ledger. Locking clears the displayed accounts, statement preview, selections and purchase details.

The sandboxed app stores `Stashed/ledger.sqlite` in its Application Support directory. Its ledger directory and database files are accessible only to the owning user through their Unix permissions. Stashed verifies that SQLCipher encryption and database memory sanitization are active when opening the ledger. Its random 256-bit database key never rests in plain form. A keyring beside the ledger seals one copy for this Mac's Secure Enclave, which asks for Touch ID or your login password, and one for a recovery key you keep away from the Mac. Macs without a Secure Enclave, such as virtual machines, use a wrapping key in the login Keychain instead. The recovery key opens the ledger on a replacement Mac. An encrypted `.stashedbackup` carries only the recovery copy, so restoring one needs the recovery key. The optional SimpleFIN access URL, which carries the bank connection's credentials, is stored inside the encrypted ledger, so it can be read only while the workspace is unlocked; an earlier release's Keychain copy moves in on the next unlock and is deleted. Locking overwrites the ledger key in memory with zeros, and a copied recovery key is cleared from the clipboard after a minute or on lock.

Net worth is hidden in the menu bar by default. Enable it in Settings while your personal workspace is unlocked. Optional payment reminders show a due day and generic text. Multiple payments due the same day share one reminder. Turning reminders off clears Stashed’s pending and delivered payment notifications.

Automatic sync checks on launch, activation and while the process is running, with at least six hours between automatic attempts. Sleep, shutdown, a locked workspace and unavailable network access can delay updates. The bank connection is read-only.

## Project

| Local Swift package | Responsibility |
| --- | --- |
| FinanceCore | Ledger models, Decimal calculations, recurring dates, budgeting and goal projections |
| FinanceStorage | GRDB migrations, transactional reconciliation, encrypted settings and balance history |
| FinanceIntegrations | SimpleFIN, reviewed CSV/XLSX/PDF statements, OFX/QFX, manual accounts and an optional Plaid transport adapter |
| FinanceIntelligence | Local insight rules, card rewards, purchase comparisons, the personal categorizer, the privacy gate, model categorizing, possible problems, the payday forecast, reading questions, and the tools Claude answers with and the tables they keep on the Mac |
| FinanceCloud | The Private Cloud Compute and Claude engines, including Claude for questions |
| FinanceLocalModels | The pinned model catalog, the rules for model files and the model helper's interface |
| FinanceServices | Keychain services and serialized synchronization |

The `ModelHelper` target builds `StashedModelHelper.xpc`, the sealed helper that runs open models with MLX. Only it links MLX.

The app owns its macOS scenes, navigation, permissions and native integration. The packages also declare iOS compatibility. Plaid needs a separately supplied trusted transport. Cashback offer feeds are a future integration. FinanceCloud downloads Anthropic's pinned `ClaudeForFoundationModels` package on its first build.

The pinned GRDB and SQLCipher distributions include their license notices in the app bundle. [SQLCipher GRDB fork](https://github.com/sqlcipher/GRDB.swift) · [SQLCipher Swift package](https://github.com/sqlcipher/SQLCipher.swift)

## Verify

`Scripts/check.sh` runs every package suite, the app tests and the workspace lock checks, the same as CI. Add `--ui` to include the interface tests. To run them by hand with full Xcode selected:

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
