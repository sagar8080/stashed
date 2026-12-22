# Release runbook

Stashed ships a signed, notarized Apple silicon app through [GitHub Releases](https://github.com/sagar8080/stashed/releases). GitHub hosts source checks, a full unsigned Release build and publication. A maintainer Mac handles signing and notarization. Apple credentials stay in its login Keychain.

## Public downloads on Cloudflare R2

Use this independent path when GitHub Actions is unavailable. It creates no GitHub tag, release, workflow or announcement. Leave the current release available while testing the next Mac build.

1. Create an **empty, dedicated** R2 bucket and [connect a custom hostname](https://developers.cloudflare.com/r2/buckets/public-buckets/). Everything in that bucket will be public. Disable the development URL. Never use a bucket for backups, workspaces, statements or videos.
2. Configure a [bucket-scoped Object Read & Write token](https://developers.cloudflare.com/r2/api/tokens/) in the maintainer’s shared AWS credentials file under the dedicated profile named `stashed-r2`. Use AWS CLI v2 with conditional PutObject support. Keep the secret out of the checkout, shell history and app.
3. From clean local main, run the checks, sign and notarize using the steps below. Keep the resulting version and build together. The publisher verifies the exact source revision, SHA-256, expected version, build number, signed components, staple, bundle allowlist and Gatekeeper.
4. Use `python3 Scripts/publish-r2.py VERSION BUILD ACCOUNT_ID BUCKET DOWNLOAD_HOST` to verify the archive locally. This default mode never uploads. Supply just a host such as `downloads.example.org`.
5. Only after release approval, repeat with `--publish`. This runs local CI and a redacted history scan. The publisher uploads only the checksum and app ZIP under `vVERSION/BUILD/`. [Conditional writes](https://developers.cloudflare.com/r2/api/s3/api/) protect existing objects. Both downloads must match the original bytes over HTTPS. If verification fails, investigate before sharing any link. For a correction, use a new build number.

## Personal installation

Use a **Developer ID Application** certificate with its private key in the login Keychain. Run the following from the repository root on a trusted checkout.

```sh
Scripts/sign-local.py configure
Scripts/sign-local.py build
```

Configuration records only the team and certificate fingerprint in the owner-only, Git-ignored `Config/LocalSigning.json`. With multiple identities, select the intended one locally with `configure --fingerprint` followed by its 40-character fingerprint. The private key remains in Keychain. Review certificate renewals before removing the pin and configuring a replacement.

For each update run only `Scripts/sign-local.py build`. It uses the Release privacy checks, signs SQLCipher, the Safari extension, the widget, both XPC helpers and Stashed with the pinned identity, and verifies the signed bundle. It requests a secure timestamp. Notarization and distribution remain separate. The final line prints the inspected app path, also recorded in `build/PersonalDerived/validated-app.txt` by default. Use that staged copy for installation. The raw Xcode product is unsigned.

Quit Stashed normally, replace the app in Applications with the staged copy and run `Scripts/sign-local.py verify` to check the installation. Keep the original workspace, Keychain items and bank vault. The first switch from ad hoc signing may require new macOS approval. A manual bank sync can request access. Background sync remains silent. Debug runs from Xcode use ad hoc signing and should stay separate from the personal installation.

The app and the widget share a folder named `<team>.com.stashed.personal.widget`. [Apple's rules](https://developer.apple.com/documentation/xcode/accessing-app-group-containers) let a group that starts with the signing team work without a provisioning profile or registration. The team isn't in the source, so `Scripts/build-release.sh` adds the group to copies of those two entitlement files as it signs. `Scripts/verify-release.swift` requires exactly that group on those two components and refuses it on any other. An unsigned or ad hoc build has no folder, and the setting is unavailable there. After signing, follow the check under "Figures outside the workspace" in `docs/hardening.md`.

## Before pushing

`Scripts/ci.sh` uses temporary build directories and removes them on exit. Run the release rehearsal separately when you need to keep an inspected bundle.

- The main app’s incoming network entitlement supports the temporary ChatGPT sign-in callback. It binds only to `127.0.0.1` on an ephemeral port during sign-in. The same entitlement lets the connector for other apps listen on `127.0.0.1`, only while the workspace is unlocked and the person has turned it on. Neither helper has incoming network permission. Verify with the FinanceCloud loopback tests and the signed bundle audit. Keep OAuth tokens, registration files and user account data out of builds and CI. Review [OpenAI’s eligibility rules](https://developers.openai.com/cookbook/articles/sign-in-with-chatgpt) before changing distribution or monetization.
- Keep Plaid credentials out of source, build settings, CI and release artifacts. Every developer supplies their own keys at runtime. Only the sandboxed bank helper may call Plaid’s API. Verify both XPC services, their signatures and their separate entitlements. CI uses synthetic bank responses and a disposable transport fixture. Complete the [deployment review](plaid-security.md#verification-before-release) before live distribution.
- Inspect the staged changes and history locally for private material. Run `python3 Scripts/privacy-check.py` and `python3 Scripts/test-privacy.py`. The source check examines files in the working tree, including tracked files and non-ignored additions. It cannot review the history, interpret screenshots, or identify all financial records.
- Keep statements, backups, screenshots, recordings and credentials out of the repository. Never send a working directory, source archive, test result, log, DerivedData folder or symbol bundle to a release service.
- Run `Scripts/check.sh --ui` on a disposable development account. The navigation probe measures main-thread responsiveness and renders every destination in a compact window. It also renders the rolling series, net worth movement, cash buffer, holdings and benchmark panels with fictional prices and balances. The workspace checks exercise consent cancellation and two repeated synchronizations through a simulated bank. Tests and their local results contain fictional records. Inspect the locked first launch, recovery flow, import review, all-time and monthly totals, keyboard controls, and dark appearance.
- Test external integrations separately from the offline suite. On an eligible free Trial link, verify that updating access preserves its transaction history and that two syncs leave a single set of holdings, loan terms and investment activity. Compare at least one price, cost basis and amount with the institution. For market prices, verify an opt-in lookup and matching CSV closes for a public US ticker. Keep identifiers, balances, credentials and screenshots out of test results.
- Run `Scripts/build-release.sh`. The final line of `build/ReleaseDerived/validated-app.txt` identifies the inspected staging copy. A successful run replaces the previous staged copy unless that app is running. A failed check removes its temporary stage. Treat the rehearsal as unsigned. The build product in DerivedData is an intermediate file and can include build paths.

## Public CI

Pushes to main and pull requests run a source scan and privacy tests on Ubuntu. Five independent GitHub-hosted Xcode 27 jobs cover package and app tests, bank and accounting checks, and a Release rehearsal with interrupted-write recovery. Each job uses read-only source access and discards build products. The hosted package job delegates three real Vision inference tests to the maintainer Mac. The publication script runs the complete FinanceIntegrations suite there and requires all three OCR checks to pass before creating a tag. No pull request workflow runs on a signing machine. Check the [CI results](https://github.com/sagar8080/stashed/actions/workflows/ci.yml) before publishing.

Protect main, release workflows and version tags. Limit write access to trusted maintainers. Do not provision a persistent self-hosted runner, Apple certificate, notary password, Plaid secret or model credential for this workflow. The Developer ID certificate’s name and team are publicly visible in the signature.

## Publish a release

Use a trusted Mac with Xcode 27, Metal, Python 3, GitHub CLI, Gitleaks, a configured Developer ID identity and a local notarytool Keychain profile named `Stashed`. Set `NOTARY_PROFILE` to choose another profile. Use the GitHub account with permission to push tags, create releases and dispatch Actions. Review [the notes](release-notes.md) and dependencies. Start from clean, pushed main with passing CI.

For example, to build version 1.0.0 with build number 3, run the following command with unused version and build values.

```sh
Scripts/distribute.sh 1.0.0 3
```

This builds and signs the app, checks all six signed components and submits the validated ZIP to Apple. After acceptance, the script staples the ticket and checks the expanded copy against the file manifest, source license, Developer ID and Gatekeeper. The output directory under `build/distribution` contains the ZIP, checksum and local source revision. Temporary compiler and notary files are removed on exit.

Review the app in an isolated workspace. Check locked launch, recovery, upgrades and imports with invented records. When ready to publish, issue the matching command.

```sh
Scripts/publish-release.sh 1.0.0 3
```

This command creates a new lightweight version tag, stages only the ZIP in a draft and dispatches **Publish Stashed** with the expected version and SHA-256. The workflow checks successful main CI, the tagged commit and exact ZIP digest, rejects unexpected paths before unpacking, and checks the release bundle, entitlements, ticket and Gatekeeper on a fresh Mac. It creates the checksum and checks the two asset digests and branch tip before making the draft public. GitHub also generates source archives. Videos and editor files stay separate.

### If a check fails

The workflow does not publish on failed verification. Inspect the failing step and confirm the tag, commit, signed ZIP and checksum locally. If the draft contains only the original verified ZIP and the failure was transient, rerun the workflow. If a checksum was already attached, verify both digests before retrying. Never move a published tag or replace an existing public binary. Use a new version for corrections.

After publication, download the two assets into one directory and run `shasum -a 256 -c Stashed.zip.sha256`. Compare the result with the digest on the signing Mac. Keep diagnostics and signing materials out of issues and release assets.
