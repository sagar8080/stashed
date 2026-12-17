# Stashed Plaid relay

This guide covers existing remote relay deployments. New connections use the [built-in macOS bank helper](../../docs/plaid-security.md). They require only your Plaid client ID and matching secret. The Python service is optional and stays outside the app.

Run one private relay for one owner, one Plaid developer account and one environment. Each developer supplies their own Plaid keys. Use distinct hosts or ports, state directories, bearer tokens and encryption keys for Sandbox and Production. The bearer grants access to every connection on its relay. Do not share a relay across users.

The Mac receives opaque connection handles, a short-lived Plaid sign-in URL and the account and transaction fields needed by Stashed. The relay keeps the developer secret and Plaid Link, public and access tokens on the server. It requests **Transactions** for US institutions, with up to 730 days of history. Actual coverage depends on the institution. [Plaid Hosted Link](https://plaid.com/docs/link/hosted-link/) supports polling for completed sessions. This implementation polls when the client calls finish. It does not require a public webhook or retain a transaction history on the server.

## Install

Use Python 3.11 or later on macOS or Linux with a private local filesystem. Run these commands from this directory under a dedicated, unprivileged account.

~~~sh
umask 077
python3 -m venv "$HOME/.venvs/stashed-relay"
. "$HOME/.venvs/stashed-relay/bin/activate"
python3 -m pip install -r requirements.txt
python3 -B -m unittest -v test_server
# On a Mac with Xcode 27, also verify the Swift client over loopback.
python3 -B check_client.py
~~~

The tests use an in-process fake bank, synthetic data and throwaway keys. They never contact Plaid. For Swift integration testing only, set a fresh STASHED_TEST_BEARER and run **python3 -B test_server.py --loopback**. The simulator binds to 127.0.0.1, uses Sandbox mode with synthetic responses, and exercises two sync pages followed by an empty update. Skip opening the simulated sign-in URL and call finish directly. Stop the simulator after the test.

## Configure

Create an application in the [Plaid Dashboard](https://dashboard.plaid.com/), enable Transactions and start in Sandbox. Some institutions also require [OAuth setup](https://plaid.com/docs/link/oauth/). Use your deployment's secret manager or a service manager with a protected environment file outside the checkout. Never put secrets in arguments, the app target, shell history, git, CI output or screenshots. Keep any file containing secrets readable only by the service account.

| Variable | Value |
| --- | --- |
| PLAID_ENVIRONMENT | sandbox or production, required |
| RELAY_CLIENT_ID | Your Plaid client ID |
| RELAY_CLIENT_SECRET | Your matching Plaid secret |
| STASHED_PLAID_BEARER | Random unpadded URL-safe Base64, 43–256 characters. Enter this value in Stashed. |
| STASHED_PLAID_KEY | Independent 32-byte encryption key encoded as 43 URL-safe Base64 characters without padding. Server only. |
| STASHED_PLAID_STATE | Canonical absolute directory outside the source tree, owned by the service account with mode 0700. Use a dedicated persistent volume. |
| PORT | Optional loopback port, default 8765 |

Generate the two local secrets independently. For a private interactive session, capture them without printing to stdout.

~~~sh
export STASHED_PLAID_BEARER="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
export STASHED_PLAID_KEY="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
~~~

Store both securely before starting. Reuse the same key when restarting. Losing it can prevent remote removal of active Items. With all variables set, run **python3 -B server.py**. The server verifies the encrypted state on startup. It exits with a generic error if the configuration, permissions, client ID, key or environment is inconsistent.

## Connect privately

For Sandbox development on the same Mac use **http://127.0.0.1:8765**. For every Production connection and all remote access, put a trusted HTTPS reverse proxy on the same host as the relay. Keep the upstream on loopback, use a private network or allowlist, and configure a valid certificate for the exact HTTPS origin. Forward only POST requests to the five paths below. Reject oversized requests, duplicated authorization headers and query strings. Forward the Authorization header unchanged. Set request and rate limits, disable caching, and keep access logs, request tracing, body capture and exception reporting off for these endpoints. Protect the proxy and its private keys as part of this service.

Existing remote profiles retain their origin and can update the bearer in Stashed. Link one institution at a time. Only enter banking credentials on Plaid or the institution's secure page. The relay connects directly to the fixed Sandbox or Production Plaid HTTPS host, without redirects or custom destinations.

| JSON POST path | Result |
| --- | --- |
| /v1/plaid/start | An opaque link_id and a Hosted Link URL valid for 30 minutes |
| /v1/plaid/finish | A ready flag. Poll promptly after sign-in. Repeating a successful finish is safe. |
| /v1/plaid/accounts | Account and institution metadata and current balances |
| /v1/plaid/sync | One page of up to 500 changes, a continuation cursor, update status and has_more |
| /v1/plaid/remove | An empty object after the link has been removed |

Each request requires Authorization Bearer authentication, application/json and an environment field. All operations after start require link_id. Only sync accepts cursor. Omit it on first sync. Save the final cursor with the applied changes. Restart the entire update from its initial cursor on a pagination mutation as described by [Plaid Transactions Sync](https://plaid.com/docs/api/products/transactions/#transactionssync).

The relay uses [Plaid's duplicate Item guidance](https://plaid.com/docs/link/duplicate-items/) to check institution, normalized account name, mask and account type before exchange, then checks account data including any persistent ID after exchange. Distinct cards at one bank can coexist. These comparisons are heuristic. A missing mask or changed name may evade detection. Overlap with an existing account rejects the whole new connection, including any newly selected accounts. Failed cleanup keeps the new token for retry. Use one local filesystem and one deployment per state directory. Advisory locks serialize operations across requests. The SQLite payload uses AES-256-GCM bound to the environment and client ID. Keep encrypted backups and their corresponding keys separately.

## Disconnect and rotate

Use Stashed to disconnect each bank **before** switching servers, resetting the app, or deleting a server. [Plaid Item removal](https://plaid.com/docs/api/items/#itemremove) revokes access. Removing a local file or rotating a bearer cannot revoke an Item. A pending handle can be discarded without exchanging its public token. Close any unfinished sign-in pages.

If the Mac has lost its handles, stop the old service, load its original configuration and run **python3 -B manage.py revoke-all --confirm** on its host. This intentionally revokes every Item in that deployment. Successful removals are checkpointed individually. If removal fails, retain the database and keys, check the Plaid Dashboard and retry after correcting the cause. Confirm the old Items have been removed before retiring the deployment.

An interrupted public-token exchange can leave the relay unable to prove whether Plaid issued a token. It reports EXCHANGE_UNCERTAIN and refuses to exchange the token again. Verify and remove any orphaned Item through the Plaid Dashboard or Plaid support. Only after confirming **all** such Items have been handled, run **python3 -B manage.py forget-uncertain --confirm** offline to discard those unresolved local markers. This command cannot revoke remote access.

- **Bearer rotation** — stop the relay, replace STASHED_PLAID_BEARER with fresh random material, restart, and update the Mac's credential. Keep the state key unchanged.
- **Plaid secret rotation** — follow the Plaid Dashboard rotation workflow for the same client ID and environment. Replace RELAY_CLIENT_SECRET in the service manager and restart. Verify sync before retiring the old secret.
- **Encryption key rotation** — stop the service, back up the private state directory and retain the old key securely. With the old configuration loaded, set STASHED_NEXT_KEY to a new independent 32-byte key in the same encoding. Run **python3 -B manage.py rotate-key**. On success replace STASHED_PLAID_KEY with that new value, unset STASHED_NEXT_KEY and restart. Keep both keys until the new state opens successfully. Securely retire old backups and keys according to your retention policy.
