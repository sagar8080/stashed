# Contributing to Stashed

The fastest way to explain a financial bug is a tiny ledger someone else can reproduce. Start with invented accounts, dates and amounts. Keep real statements, transaction descriptions, screenshots, identifiers and credentials private, even when reporting an import problem.

For possible data exposure or a way around the workspace lock, follow the [security reporting guide](SECURITY.md).

## Reproduce a problem

Include your macOS version, Stashed revision or build, the screen you used, the steps, and the expected and actual results. For a calculation, include the currency, date range, posting status and arithmetic.

For example, record a $42.15 card purchase and a $2.15 refund, then pay the $40 card balance from checking. Include both sides of the payment. Spending should be $40 and the payment should contribute $0 to income and spending. Repeat with one side missing to check how the app presents incomplete coverage.

## Make a change

1. Follow the [build instructions](README.md#build-from-source). Use Debug with fictional records. The [package map](docs/guide.md#project) explains where to start.
2. Write a failing test for a bug or describe how to exercise a UI change. Put arithmetic in [FinanceCore](Packages/FinanceCore) and use Decimal for money. Keep currency and evidence of missing data explicit.
3. Check the [accounting decisions](docs/adr/0001-economic-ledger.md) and [sync guarantees](docs/adr/0002-synchronization-reliability.md) before changing those behaviors. For interface work, follow the [design system](DESIGN.md) and check small windows, light and dark appearances, keyboard access and hidden values.
4. Keep the diff focused. Update the [user guide](docs/guide.md) if the workflow changes.

## Check your work

Run these commands at the repository root for accounting or documentation changes, as applicable.

```sh
swift test --package-path Packages/FinanceCore
python3 Scripts/test-privacy.py
python3 Scripts/privacy-check.py
git diff --check
```

| Change | Additional checks |
| --- | --- |
| App or package integration | `Scripts/check.sh` |
| Navigation or UI | `Scripts/check.sh --ui` on a logged-in Mac with UI automation enabled |
| Bank synchronization | `Scripts/verify-bank.sh` with offline fixtures |
| Ledger arithmetic and invariants | `Scripts/verify-hardening.sh` |

The [verification guide](docs/hardening.md) explains coverage and limitations. No live bank connection is required for the accounting suite.

## Open a pull request

Explain the user-visible change, how you verified it and any checks you skipped. Flag schema changes, data migrations, new external requests or changes to permissions. For visual changes, describe a repeatable path through the fictional workspace. Review the staged diff and keep generated builds, media, logs and local signing settings out of the patch.

Contributions are made under the [MIT license](LICENSE). Include attribution and license information for any new third-party work.
