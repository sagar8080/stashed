# Stashed

**Every dollar you have, tracked on your Mac and nowhere else.**

Stashed is a native, local-first personal finance app for macOS, inspired by Rocket Money and built entirely in Swift. Your accounts and transactions live in an encrypted database on your Mac, not on someone's server. The goal: track every dollar, cut unnecessary spending, get the most out of your rewards, and build wealth faster.

> **Early development.** Stashed isn't released. The MVP list below is what the first version is meant to do, not a list of finished features.

## What works today

- **An encrypted ledger that stays local.** SQLCipher, with the key sealed by your Mac's Secure Enclave and by a recovery key only you hold.
- **Your data, your way in.** Read-only bank sync through SimpleFIN, or statements as PDF, CSV, Excel or OFX/QFX. Statements are read on-device, scanned pages included, with non-US dates, decimals and headers.
- **Imports you can check.** PDF statements reconcile against their printed balances, and importing the same statement twice never duplicates it.
- **The picture.** Cash flow, spending, net worth and five years of history; budgets, savings goals and a calendar of recurring payments; card rewards, local insights and net worth in the menu bar.
- **Review, which learns from you.** One place for uncategorized merchants, likely transfers, new recurring charges and possible problems such as a duplicate charge or a trial that turned paid, with suggestions learned on your Mac from your own choices. A model can suggest the rest: an open model you choose, run in a sealed helper on Macs with 24 GB or more; Apple's on-device model; or on smaller Macs an optional cloud model that receives only cleaned merchant names, after you see each request. [How it stays private](docs/intelligence.md)
- **A workbook for questions, and Until payday.** Ask about your money in your own words, and each answer is kept on a page with the working behind it: a model reads the question into a search you can see and change, and Stashed works out the answer and its tables from your ledger. Turn on Claude and each page becomes a conversation that can compare months and explain changes, working from rounded totals Stashed adds up on your Mac; it never sees a merchant's name, a date or an exact amount. Overview estimates how low each account may get before your next pay.
- **A ledger engine ahead of its screens.** Rules, splits, transfer matching, undo for any import, search and CSV export are built and tested; their screens come next.

## MVP scope

- **Account aggregation:** bank accounts, credit cards and savings in one place
- **Expense tracking:** automatic categorization and spending analysis
- **Subscriptions:** detect recurring payments and price increases
- **Budgeting:** monthly budgets with limits you can watch
- **Net worth:** assets, liabilities and balance history together
- **Savings:** goals, plus places to cut back
- **Cash flow forecasting:** future balances, expenses and shortfalls
- **Financial calendar:** upcoming bills, paychecks and due dates
- **Insights:** unusual spending, with what to do about it

## Where it's headed

Next up:

1. **Finish the ledger screens:** rules, splits, transfer suggestions, import history and undo, search and export, with a full design pass and dark mode.
2. **Scale and sync:** analytics in SQL, a background sync inbox, duplicate detection across bank sync and statements, on-device categorization.
3. **Ship:** onboarding, accessibility, a privacy manifest, then TestFlight and the App Store.
4. **iPhone:** the packages already target iOS; add encrypted CloudKit sync between devices.

After the MVP:

- **Credit card optimization:** the best card you own for each purchase
- **Cashback:** Rakuten, Capital One Shopping and merchant offers
- **Shopping assistant:** prices, discounts, rewards and whether you can afford it
- **Rewards tracking:** cashback, points, unused benefits and missed rewards
- **Subscription cancellation:** help cancelling subscriptions and negotiating bills
- **Credit monitoring:** score, utilization and outstanding debt
- **Investments:** portfolio performance and asset allocation
- **Simulation:** major purchases, income changes and long-term wealth
- **Personal AI assistant:** answers to money questions and proactive recommendations
- **Menu bar companion:** summaries, alerts and savings opportunities

## Build and run

You need macOS 27 on Apple silicon and Xcode 27 or newer. Open `Stashed.xcodeproj`, choose the **Stashed** scheme and **My Mac**, and press **⌘R**. The app opens with a fictional workspace; your personal workspace is separate, locked and encrypted.

```sh
Scripts/check.sh
```

That runs the design check, every package's tests, the app tests and the workspace lock checks, the same as CI. The [guide](docs/guide.md) covers importing data, using the ledger, storage and security, release signing and the full test suite. The interface follows [DESIGN.md](DESIGN.md); [the rationale](docs/design/rationale.md) explains each rule.

| Package | Responsibility |
| --- | --- |
| FinanceCore | Ledger models, Decimal math, categorization, transfers, search, budgets and goals |
| FinanceStorage | Encrypted GRDB database, migrations, import history and edits |
| FinanceIntegrations | SimpleFIN, statement readers (PDF, CSV, Excel, OFX/QFX) and manual accounts |
| FinanceIntelligence | Local insights, card rewards, purchase comparisons, learned categories and the privacy gate |
| FinanceCloud | Optional cloud models: Private Cloud Compute and Claude |
| FinanceLocalModels | The pinned catalog of open models and the sealed helper's interface |
| FinanceServices | Vault and keyring, Keychain and sync |
