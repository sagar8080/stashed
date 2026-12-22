# Accounting and recovery verification

Run these checks on a development Mac with the pinned toolchain. All automated inputs are fictional. The checks require no personal workspace or bank connection.

| Command | What it checks |
| --- | --- |
| `Scripts/check.sh` | Design rules, package and app tests, encrypted storage and workspace lifecycle. |
| `Scripts/check.sh --ui` | Adds macOS UI automation. Use a logged-in test desktop. |
| `Scripts/verify-hardening.sh` | Runs 4,000 deterministic seeds of 500 events against independent signed integer-cent totals. A failing seed can be replayed by specifying its number as the final round. |
| `Scripts/build-release.sh` | Builds an unsigned local app and checks its bundle. |
| `Scripts/verify-intake.sh` | Uses the optimized objects from the preceding build. Tests abrupt termination, encrypted database recovery, CSV intake and Overview calculations. `--recovery-only` skips timings. |
| `python3 Scripts/privacy-check.py` and `python3 Scripts/test-privacy.py` | Check source paths and content, then exercise rejection of disguised files, diagnostic code, unexpected resources and archive changes. |

The CI job runs the synthetic accounting and interruption checks. CI never requests access to a personal ledger. A passing run verifies the tested behaviors and inputs. It cannot certify an arbitrary institution's statement format or prove that all of a person's accounts are present.

## Accounting invariants

- Source amounts must be allocated once. Pending entries stay outside actuals. Each journal event balances by currency.
- Generated pay, pay reversals, interest, purchases, refunds and transfers must produce the independently calculated income, net spending, cash change and gross movement. The operating Sankey must balance.
- Large groups of equal payments must leave doubtful matches unconfirmed. The matcher considers up to 16 inflows per debit within the date window. In a denser window, it also blocks automatic pairing for the affected credits. Review suggestions may be incomplete.
- Conflicting balances and transaction IDs in a selection defer all documents involved in the conflict. A structurally invalid file cannot prevent an unrelated valid import.
- Malformed numeric values in storage must stop the read. A valid numeric prefix cannot establish an amount.

## Recovery boundaries

A missing or empty database alongside a keyring is a recovery condition. Preserve the folder and use a verified encrypted backup. Do not create a blank file or discard the keyring.

Restore checks the staged database and its relationships before replacing the workspace. Until the final rename, Stashed keeps the old files in a private pending directory. The next normal opening rolls back an interrupted replacement. After a successful restore the previous ledger and keyring stay together in a dated Replaced folder. The tests simulate interruptions between file moves, including a second interruption during rollback.

The storage tests inject failure during a grouped import and set a page quota on a disposable connection to exercise SQLite's disk-full response. The separate process test exits with uncommitted writes after dirty pages have reached disk. It verifies rollback, integrity and subsequent writes in another process. These checks do not simulate physical drive failure or sudden power loss.

## Intake timing

The initial optimized CSV run used fresh, unlocked disposable stores. Each workload had 30 new-process runs and 30 warm runs. The timer starts at file reading and stops after the reconciled Overview model is built. The test checks the expected number of transactions, balances and flow totals in every run.

| Synthetic workload | New process p95 | Warm p95 |
| --- | ---: | ---: |
| 1 file, 100 entries | 41.4 ms | 33.0 ms |
| 12 files, 1,200 entries | 334.0 ms | 299.9 ms |

Startup, unlocking, picker interaction, UI rendering, system cache eviction and PDF recognition are outside this measurement. The full rendered timing gate in [ADR 0001](adr/0001-rollout.md) remains open.

## Figures outside the workspace

The widget runs in its own process and can't open the ledger. When a person turns on **Show figures in the desktop widget**, Stashed writes one file for it: safe to spend, the day it runs to, up to three bills with their names, amounts and dates, and an account name if there are several cash accounts. The file isn't encrypted. Anything with access to the person's files and macOS's permission to read another app's data could read it while it exists.

- It sits in a folder only programs signed by the same team may open without a prompt, readable by its owner only, in a cache location left out of backups.
- Stashed deletes it on lock, hide, quit and erase, when the setting goes off, and at the next launch after a crash. It expires after 30 minutes unless the open app renews it. The widget refuses an expired file and deletes it.
- macOS keeps the widget's last drawing and redraws it when asked. The drawing holds its own end time, so figures leave the desktop at the 30-minute mark even if a redraw is delayed. Deleting a file does not overwrite the disk.

`Scripts/ForesightChecks.swift` exercises each of these against a temporary folder. The signed folder itself needs a signed build: turn the setting on, add the widget, lock, and confirm that `~/Library/Group Containers/<team>.com.stashed.personal.widget/Library/Caches` is empty.

## Notifications and reports

A notification's identifier is random and it has no metadata. What it was about is in the encrypted workspace. Problem reports are written from numbers and an allowed list of code names. `ProblemReportTests` puts private strings in every field macOS could fill and checks that none appear.

## Private verification

The optional Debug launch argument `-verifyPersonalLedger YES` requests macOS owner authentication and reads an existing vault through a read-only connection. Stashed applies migrations only to an in-memory copy. The diagnostic checks source allocation, journal balance, monthly and All Time totals, both flow calculations and the relationship between Overview and reported closes. It returns a fixed status and exits. It does not open the normal workspace, synchronize or export statements. Keep this check off CI. Never attach a personal ledger, keyring, screenshot or private comparison to a build or issue.

An arithmetic pass with partial coverage means only that the available entries agree internally. Check missing dates, unresolved entries, one-sided movements and unmatched balance periods inside the unlocked app. Independent verification of the complete picture requires original statements for the relevant checking, savings, card, loan and investment accounts over the same dates.
