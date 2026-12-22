![Stashed — Personal finance for Mac. A fictional Pulse dashboard shows net worth, spending and cash flow.](docs/images/stashed.svg)

# Stashed

**Stashed is an open source personal finance app for Mac.** Follow a change in spending back to the purchases that caused it. Then see what changing one habit could mean for your next payday, your savings goals or a long-term investment.

Built with SwiftUI and Swift Charts. Your ledger lives in an encrypted database on your Mac. Bank connections and cloud models are optional.

**Apple silicon** · **macOS 27+** · **Swift 6** · **[MIT license](LICENSE)**

[Watch the demo](https://sagardas.info/products/stashed/#video) · [Get started](#get-started) · [Explore the charts](#explore-the-charts) · [Privacy](#privacy-and-recovery) · [Build from source](#build-from-source) · [Contribute](CONTRIBUTING.md)

## Why did spending go up by $60?

Imagine you spent **$3,046** in the first 16 days of December, up from **$2,986** over the same days in November. Dining alone went up **$150**. Where did the other $90 go?

![Illustrative waterfall. Dining rose $150. Groceries fell $45, shopping fell $30 and transport fell $15. The net increase was $60.](docs/images/drivers.svg)

1. **Find the change.** Open **Insights → Changes**. Three categories fell by a combined $90, offsetting most of the increase in dining.
2. **Check the receipts.** In **Spending**, open Dining. In this example, two extra meals cost $90 and $60. Press **⌘K** to ask “How did dining change?” and inspect the figures behind the answer.
3. **Try a different plan.** In **Opportunities**, preview spending $150 less each month. With $2,400 left to save for a trip, increasing monthly savings from $250 to $400 brings the goal within six deposits instead of ten.

All figures here are fictional. A preview leaves your ledger and bank accounts unchanged.

## Get started

**[Download Stashed for Mac](https://github.com/sagar8080/stashed/releases/latest/download/Stashed.zip)** · [SHA-256 checksum](https://github.com/sagar8080/stashed/releases/latest/download/Stashed.zip.sha256) · [Release notes](https://github.com/sagar8080/stashed/releases)

Unzip the signed and notarized app, move Stashed to Applications and open it. To try the app with fictional accounts, [run the Debug build](#build-from-source). Release builds open locked and omit the development workspace.

1. **Set up your personal workspace.** You need Touch ID to create it. Keep the recovery key somewhere safe, separate from your Mac and its backups.
2. **Add your accounts** with **⌘N**. Choose Plaid, SimpleFIN, a manual balance or a statement. Press **⌘I** to import PDF, CSV, XLSX, OFX or QFX files. Statements are optional for connected accounts.
3. **Check coverage.** Include the accounts on both sides of your transfers, especially checking, savings and credit cards. Choose **Home ▸ Overview** for all recorded activity in one currency, or switch to **Month**. The import receipt flags drafts that need attention. They stay out of totals until posted.

[User guide](docs/guide.md) · [Account coverage](docs/guide.md#what-to-include-for-a-complete-picture) · [Resolve a balance difference](docs/guide.md#when-the-balances-differ)

## Explore the charts

| Question | Where to look |
| --- | --- |
| How am I doing? | **Home** shows what is safe to spend, what needs attention, what is due and how your net worth moved. Open a finished month as a short review. |
| Is this a trend? | **Insights → Trends** compares monthly bars with a rolling average. Check budget usage on the gauge and category shares in the treemap. |
| What drove the change? | **Insights → Changes** pairs a waterfall with merchant comparisons and a bubble chart of purchase frequency and size. |
| When do I spend most? | **Insights → Calendar** puts individual purchases on a scatter plot and daily totals on a calendar. Test a change against the balance forecast. |
| Where did my paycheck go? | **Cash flow** traces income through a Sankey diagram. **Spending** takes you from a slice of the category donut to the underlying purchases. |
| What if I saved more? | **Goals** compares timelines. **Investments** and **Insights → What if** show how contributions, time and hypothetical returns affect the outcome. |
| What can I spend before payday? | Preview a purchase on **Home**. Under **Plan**, open **Recurring** to check upcoming bills or **Budgets** to adjust limits. |
| What could I stop paying for? | **Subscriptions**, under **Plan**, shows the yearly cost, each price rise and any charge after you cancelled. |
| Which card should I use? | **Cards** picks the best card for each category, estimates what you earned and missed, and weighs each annual fee. Tick off its credits before they end. |

**Ask Stashed** supports follow-up questions. Try “Why did my spending change last month?” and then “What if we exclude rent?” Check the calculation and account coverage before acting on the answer. [How Ask works](docs/guide.md#ask-a-question)

## In development on Mac

These features are in the source tree for the next build. The existing public download predates them.

- **Investments** breaks down reported accounts into holdings and shows gains where cost is known. Compare transfer-adjusted returns against a price series from CSV or an opt-in Alpha Vantage lookup. Test repayment strategies and retirement plans with adjustable fees, income and taxes.
- **Opportunities** estimates your cash runway, flags possible shortfalls and compares card rewards. **Insights** includes daily spending averages for 30, 90 and 365 days.
- **Spending → Receipts and taxes** reads a receipt on this Mac. Check the suggested charge, edit item categories and split an exact match. Export annual totals by review group.
- **Recurring** lets you add an expected date to Calendar or Reminders. A second widget shows what is safe to spend while Stashed is unlocked, once you turn it on.
- [Optional Plaid details](docs/plaid-security.md) can be enabled on an eligible new or existing connection after explicit free Trial confirmation. The default connection stays limited to Transactions.

## How the numbers work

- **Spending** counts purchases once. Refunds reduce spending. Paying a card bill or moving money into your own savings account is a transfer. **Overview → Money movement** shows matched transfers, one-sided entries and money in transit.
- **Cash flow** measures income less spending over a period. **Net worth** measures assets less liabilities at a point in time. A monthly surplus alone cannot tell you your net worth.
- **Balance history** distinguishes bank reports from estimates reconstructed using posted transactions. **Balance check** reconciles each account against reported balances. A gap means the available records cannot establish a total.
- **Categories** respect your edits and rules. Specific bank categories, merchant history and optional on-device suggestions help classify purchases. Review ambiguous entries or [hide a merchant name](docs/guide.md#private-merchant-names).

<details>
<summary><strong>Missing a deposit after a bank sync?</strong></summary>

Press **⌘R**, then open **Add data → Plaid**. Check when Stashed last contacted Plaid and when Plaid last checked the bank. **Find a missing deposit** can search by account, date and optional amount. Pending credits and expected pay stay out of reported income.

A normal sync checks the existing feed. **Request bank refresh** is separate and requires confirmation that the connected team is on the free Trial plan. Other plans may incur charges. [Synchronization design](docs/adr/0002-synchronization-reliability.md)

</details>

## Privacy and recovery

**On your Mac.** SQLCipher encrypts the personal ledger. Stashed locks on sleep, user switching or inactivity. Protect original statements, converted files and plaintext exports separately. [Storage and recovery](docs/guide.md#local-storage-and-background-activity)

**Bank access.** Each developer supplies their own Plaid credentials at runtime. The read-only integration runs through a helper on the same Mac. Sandbox previews stay separate from personal data. Manual sync and adding details to an existing bank link can request macOS Keychain approval. Background checks stay silent. [Review the security boundaries before using live keys](docs/plaid-security.md).

**Intelligence.** Common questions work offline. Apple Intelligence and compatible downloaded models can help on supported Macs. Cloud assistance starts off. Eligible ChatGPT users can sign in and preview requests before sending them. Claude requires a separately provisioned build. Stashed calculates the figures locally. [Models and controls](docs/guide.md#intelligence)

## Build from source

Use Xcode 27 with the macOS 27 SDK on Apple silicon. The first build downloads the pinned dependencies. Install the Metal Toolchain once if needed.

```sh
xcodebuild -downloadComponent MetalToolchain
open Stashed.xcodeproj
```

Choose the **Stashed** scheme and **My Mac**, then press **⌘R**. Use the fictional workspace for development. You can run the accounting tests independently of the app.

```sh
swift test --package-path Packages/FinanceCore
```

[Command-line build](docs/guide.md#run) · [Personal signing](docs/release.md#personal-installation) · [Verification](docs/hardening.md) · [Release runbook](docs/release.md)

## Contributing

A small example with an exact expected result is a great first contribution. Start with the [contributor guide](CONTRIBUTING.md) and the [package map](docs/guide.md#project). For changes to how money is counted, read the [ledger design](docs/adr/0001-economic-ledger.md). For interface changes, see the [design system](DESIGN.md).

Use invented data in issues and pull requests. Keep statements, account details, credentials and private screenshots out of the repository. [Report a security issue privately](SECURITY.md).

## License

[MIT](LICENSE) © 2026 Stashed contributors. Third-party dependencies retain their own licenses. See the [bundled notices](Packages/FinanceStorage/Sources/FinanceStorage/Notices/).
