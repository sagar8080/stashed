# Plaid security review

Reviewed December 15, 2026. Stashed now ships source for an on-demand bank service. New connections use the developer’s own client ID and environment-specific secret. The operating system launches the helper with the app’s private XPC service mechanism. There is no listening port, background login item, service password, shared developer account or server URL to configure.

## Scope of read-only access

Stashed requests only the [Transactions product](https://plaid.com/docs/api/products/transactions/). It reads the linked accounts, institution name, [cached balances](https://plaid.com/docs/api/accounts/) and transaction changes. The balance may predate the last sync. Only posted transactions enter totals. The UI has no operation for transfers, payments, changes to bank accounts or additional product consent.

The helper permits nine upstream operations. Four manage consent and the link lifecycle (create a hosted session, check the session, exchange its single-use token and revoke an Item). Four read accounts, look up institution metadata, check Transactions status and synchronize transactions. The ninth, Transactions Refresh, is restricted to a foreground request with explicit free Trial confirmation per use. The Production environment alone cannot identify billing eligibility. Never enable it without checking the connected team's Dashboard. Other plans can incur a charge. A cooldown is saved before dispatch and this request is never retried automatically. With unattended reads allowed, an acknowledged refresh schedules one silent incremental read after 30 seconds. This follow-up cannot call Transactions Refresh. The caller cannot choose the destination, path, headers, product list or upstream request body. Only fixed Plaid HTTPS origins are accepted. Redirects, URL caching and cookies are disabled.

This restriction applies to Stashed. Plaid developer credentials can have broader permissions outside the app. Protect them accordingly. Check the accounts and permissions in the institution’s consent screen before approving. Other Plaid products, periodic refresh and live connections are off by default. An approved connection runs its first sync when the user confirms completion.

By default, Stashed makes up to four follow-up checks per unfinished link for missing history and category updates. The encrypted directory retains the retry count across locks. A new sync or an unlock after a six-hour cooldown can start another attempt. Stashed cancels the timer on lock and pauses automatic checks after bank errors or requests for account review. **Settings → Plaid updates while unlocked → Manual only** disables these checks and periodic refresh. An existing explicit opt-out stays in effect. Periodic refresh requires a separate choice, and all background bank reads require an unlocked Personal workspace.

## Trust boundary

[Plaid’s API guidance](https://plaid.com/docs/api/) requires long-lived tokens to stay off the client. The [launch checklist](https://plaid.com/docs/launch-checklist/) also calls for keeping Item IDs server-side. The helper isolates these values from the UI and ledger, but it runs on the same end-user Mac. A compromise of that Mac can affect both processes. Process isolation alone does not establish that this deployment meets Plaid’s server-side requirements. Confirm the deployment model with Plaid before handling live accounts or distributing it. Where a separately hosted backend is required, keep production connections on an independently secured backend.

| Component | Data and controls |
| --- | --- |
| Stashed | The unlocked setup form accepts two masked values. It clears both on submission, environment change and dismissal. Initial setup and rotation pass them in memory to the authenticated helper. The UI never receives a Plaid access token or Item ID. The encrypted ledger retains opaque handles, profile ID, mappings, cursors, imported financial records and sync preferences. |
| Bank helper | The XPC service has its own app sandbox and outbound networking. It has no user-selected file entitlement, group container or ledger database access. It protects Production credentials, Plaid tokens, Item IDs and duplicate checks with AES-256-GCM, binding ciphertext to the profile and environment. The random 256-bit key uses a dedicated login Keychain entry. The sealed state is excluded from system backups by the helper and is outside Stashed workspace exports. |
| Transport | The XPC peers verify signing requirements before sensitive messages. Release expects the matching team, signing policy and bundle identifiers. Ad-hoc Debug uses hashes of the local app and embedded service. Debug allows developer inspection and should be used with test data. Credential rotation, linking and disconnecting require a live, unlocked Personal workspace. They reuse the session without a second local identity check. Locking invalidates IPC, cancels outstanding work and clears the visible session. |
| Browser | [Hosted Link](https://plaid.com/docs/link/hosted-link/) handles bank authentication directly. Treat the short-lived browser URL and browser history as sensitive. Never enter a bank password into the developer fields. |
| Sandbox | Credentials and the preview live in memory, isolated from Production storage. Test activity cannot be applied to the ledger. Choose **End test** before leaving to remove the test link. Locking or quitting clears local state and cannot revoke remote access by itself. |

## Bank activity diagnostics

The helper extracts only the upstream transaction check times and an attention flag from Item status. An encrypted receipt records the local commit, balance observation, posting changes and a projection identifier. Pending credit evidence is capped at 128 items per link and pruned on each successful read after 14 days. Disconnect clears the receipt. A manual search compares the account, date and optional amount on the Mac. History comparison uses the existing linked feed and transmits none of those search parameters.

## Data integrity

Each bank has its own cursor. The client reads every [change page](https://plaid.com/docs/api/products/transactions/#transactionssync) before saving. A pagination mutation restarts at the original cursor. An encrypted database transaction commits changes, mappings and cursor together. An unresolved match pauses only that bank. Statement evidence survives a bank removal. Undo can restore the removed posting and its personal edits.

The service checks for [duplicate Items](https://plaid.com/docs/link/duplicate-items/) before and after exchange. Identifiers, names and masks can change. Check ambiguous matches against the original statement. On the [Trial plan](https://support.plaid.com/hc/en-us/articles/39994173227159-What-is-the-Plaid-Trial-plan), duplicate connections can count toward the limit and removal does not restore a slot.

## Rotation, migration and recovery

The sandboxed bank helper uses the app’s [macOS login session](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingXPCServices.html). Only the opening status request of a manual production sync can ask macOS for the login Keychain password. The helper accepts `manualSync` exclusively on that read-only endpoint. The password never enters Stashed. For every other operation, including background reads, subsequent banks, pagination, Trial refreshes and all writes, the helper sets a noninteractive authentication context and temporarily disables login Keychain UI under a process-wide lock. A verified read key can be reused only for an unchanged vault in the same authenticated XPC session. Writes verify their own key.

If macOS denies access or the user cancels, Stashed stops the batch and pauses the affected profile until the next manual sync. Local ad-hoc builds can change signing identity on update, so an older Keychain item may be inaccessible to the new binary. Retain the original Keychain item and encrypted vault. Use a consistent signing identity for updates. No credentials are reset as a side effect of a failed read.

1. In **Settings → Manage Plaid connections**, choose **Update credentials**. Use the original client ID and its replacement Production secret. The helper checks the pair with Plaid before replacing saved credentials. Complete rotation in the [Dashboard](https://dashboard.plaid.com/developers/keys).
2. **Disconnect** each live bank before replacing the workspace, erasing the Mac or changing devices. Stashed requests [Item removal](https://plaid.com/docs/api/items/#itemremove) before discarding a live link. Disconnecting the last link deletes the helper vault and its key. Financial records remain in the ledger. A restored backup on a new Mac cannot supply the old helper’s keys.
3. If exchange was interrupted, check Plaid for an orphaned Item before retrying. If a link is unavailable on a replacement Mac, disconnect on the original Mac or verify revocation with Plaid. **I verified revocation** removes a missing or uncertain local reference only. Keep the original vault and Keychain intact until revocation is confirmed.
4. Previous direct desktop connections remain inactive. Revoke any old Items, rotate the prior developer secret, then choose **Remove old credentials**. Earlier backups may still contain those credentials. New exports omit the legacy setting. Review earlier imports manually because the original records lack reliable environment labels.
5. Existing [remote relay](../Tools/Plaid/README.md) connections retain their origin and separate Keychain bearer. Stashed never forwards the new setup fields to that relay. Disconnect previous relay links before switching to the built-in helper.

## Verification before release

Run `Scripts/verify-bank.sh` for offline engine, encrypted vault and transport fixtures. The workspace tests cover denial, Sandbox separation, first import, lock, reopen, opt-in refresh, credential rotation and disconnect. The privacy gate checks endpoint and product restrictions, helper entitlements, packaging and common credential patterns. Fixtures contain no real accounts.

- Exercise the signed artifact with the real login Keychain, including rotation, failed authentication, removal, upgrades and damaged storage. Verify that the release app and both XPC services have the intended signatures and entitlements.
- Test real Sandbox Hosted Link, initial and historical updates, duplicate detection and disconnect before using real credentials. Never attach tokens, sign-in URLs, screenshots or private statements to diagnostics.
- Confirm the hosting model and [OAuth requirements](https://plaid.com/docs/link/oauth/) with Plaid. The local service uses polling. There is no public webhook listener or in-place sign-in repair flow. Review the [launch checklist](https://plaid.com/docs/launch-checklist/) before broader distribution.
