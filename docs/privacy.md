# Privacy

Stashed is a Mac app. There is no Stashed account and no Stashed server. The people who make it receive nothing from it: no records, no usage figures and no crash reports.

_Last changed December 22, 2026._

## What stays on your Mac

Accounts, balances, transactions, notes, tags, budgets, goals, cards, receipts and conversations are kept in one database on your Mac. The database is encrypted, and opens with Touch ID or with the recovery key only you have. It locks when your Mac sleeps, when you switch users and after a few idle minutes.

Files you export, the statements you import and backups are ordinary files. You decide where they go. A backup is encrypted. An exported spreadsheet is not.

Turning on **Show figures in the desktop widget** puts what you can safely spend and your next three bills in a file outside the encrypted database, so the widget can read them. Stashed takes the file away when it locks, hides or quits. If it can't, the widget removes it within half an hour. It is off until you turn it on.

## What can leave your Mac, and only if you turn it on

| You turn on | Who is contacted | What they get |
| --- | --- | --- |
| Bank linking with SimpleFIN | SimpleFIN Bridge | Your access key and the dates being asked for. Your bank passwords are entered at SimpleFIN, never in Stashed |
| Bank linking with Plaid | Plaid | Your own developer keys and the connection being updated. Your bank sign-in happens in Plaid's window |
| Ask Stashed with ChatGPT or Claude | OpenAI or Anthropic | Your question as you wrote it, today's date, your currency, which months and categories you have, and rounded totals. Merchants, accounts and categories of your own go under made-up names. You see each question before it is sent, and **Sharing history** keeps a list |
| Cloud help naming merchants | The model you chose | Cleaned merchant names, each with a rough range of amounts, after you look over the list. No account, balance, date or note |
| Downloading a model | Hugging Face | Which model you asked for |
| Investment prices | Alpha Vantage | The symbol, and your own key |
| Checking for updates | GitHub | A request for the latest release, as any browser would make. Nothing about you or your records |
| The local connector | An assistant app on your Mac | The same rounded totals Ask Stashed uses. The assistant's own maker may receive what it reads |

Each of these companies has its own privacy policy, and what they receive is kept under it.

## What Stashed never does

- Sell, rent or share your information, or show advertising.
- Look up your merchants or your cards online.
- Put a merchant, an amount or an account in a notification, unless you ask for details in it.
- Send a problem report by itself. **Help, Report a Problem** writes one for you to read. It leaves your Mac only if you send it.

## Leaving

**Erase Personal Workspace** in Settings deletes the database and its keys. Disconnect a linked bank first, so the access is withdrawn as well. Deleting the app alone leaves the encrypted database on your Mac.

## Questions

Ask through the [issues page](https://github.com/sagar8080/stashed/issues), and never include real figures. Report a security problem as [SECURITY.md](../SECURITY.md) describes.
