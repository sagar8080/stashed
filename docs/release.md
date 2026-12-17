# Release runbook

Stashed distributes a Developer ID app for Apple silicon. Stashed source is available under the [MIT license](../LICENSE). The CI and signed distribution workflows in this checkout require a private repository. They skip public repositories. Run local checks before pushing public changes and keep signing infrastructure isolated. Before publishing source, review outgoing history, fixtures, development workspace, design studies and generated media for private data and third-party rights. Review the contents of a clean checkout separately from the signed app. Use a separate distribution repository containing only public release information. Its source archives must be safe to share on their own.

## Personal installation

Use a **Developer ID Application** certificate with its private key in the login Keychain. Run the following from the repository root on a trusted checkout.

```sh
Scripts/sign-local.py configure
Scripts/sign-local.py build
```

Configuration records only the team and certificate fingerprint in the owner-only, Git-ignored `Config/LocalSigning.json`. With multiple identities, select the intended one locally with `configure --fingerprint` followed by its 40-character fingerprint. The private key remains in Keychain. Review certificate renewals before removing the pin and configuring a replacement.

For each update run only `Scripts/sign-local.py build`. It uses the Release privacy checks, signs SQLCipher, the Safari extension, both XPC helpers and Stashed with the pinned identity, and verifies the signed bundle. It requests a secure timestamp. Notarization and distribution remain separate. The final line prints the inspected app path, also recorded in `build/PersonalDerived/validated-app.txt` by default. Use that staged copy for installation. The raw Xcode product is unsigned.

Quit Stashed normally, replace the app in Applications with the staged copy and run `Scripts/sign-local.py verify` to check the installation. Keep the original workspace, Keychain items and bank vault. The first switch from ad hoc signing may require new macOS approval. A manual bank sync can request access. Background sync remains silent. Debug runs from Xcode use ad hoc signing and should stay separate from the personal installation.

## Before pushing

`Scripts/ci.sh` uses temporary build directories and removes them on exit. Run the release rehearsal separately when you need to keep an inspected bundle.

- The main app’s incoming network entitlement supports the temporary ChatGPT sign-in callback. It binds only to `127.0.0.1` on an ephemeral port during sign-in. Neither helper has incoming network permission. Verify with the FinanceCloud loopback tests and the signed bundle audit. Keep OAuth tokens, registration files and user account data out of builds and CI. Review [OpenAI’s eligibility rules](https://developers.openai.com/cookbook/articles/sign-in-with-chatgpt) before changing distribution or monetization.
- Keep Plaid credentials out of source, build settings, CI and release artifacts. Every developer supplies their own keys at runtime. Only the sandboxed bank helper may call Plaid’s API. Verify both XPC services, their signatures and their separate entitlements. CI uses synthetic bank responses and a disposable transport fixture. Complete the [deployment review](plaid-security.md#verification-before-release) before live distribution.
- Inspect the staged changes and history locally for private material. Run `python3 Scripts/privacy-check.py` and `python3 Scripts/test-privacy.py`. The source check examines files in the working tree, including tracked files and non-ignored additions. It cannot review the history, interpret screenshots, or identify all financial records.
- Keep statements, backups, screenshots, recordings and credentials out of the repository. Never send a working directory, source archive, test result, log, DerivedData folder or symbol bundle to a release service.
- Run `Scripts/check.sh --ui` on a disposable development account. Tests and their local results contain fictional records. Inspect the locked first launch, recovery flow, import review, all-time and monthly totals, keyboard controls, and dark appearance.
- Run `Scripts/build-release.sh`. The final line of `build/ReleaseDerived/validated-app.txt` identifies the inspected staging copy. A successful run replaces the previous staged copy unless that app is running. A failed check removes its temporary stage. Treat the rehearsal as unsigned. The build product in DerivedData is an intermediate file and can include build paths.

## Configure once

1. Protect main and version tags matching `v*`. Require reviewed changes to workflows, scripts, dependencies, entitlements, resources and the bundle manifest. Require the CI checks before merging.
2. Use current GitHub Actions runner software compatible with [checkout v6](https://github.com/actions/checkout/releases/tag/v6.0.2). Provide disposable macOS 27 ARM64 runners with Xcode 27, Metal, Python 3.11 or later and the `xcode-27` label. Use a credential-free `stashed-ci` pool for checks. Same-repository pull requests can run there. Forks get only the hosted source check. Keep all developer accounts, real ledgers, shared caches and long-lived credentials off these machines.
3. Restrict a separate `stashed-signing` runner group to the protected release workflow and trusted refs. Never permit pull requests to target it. Install GitHub CLI and provision a temporary Keychain with the Developer ID Application certificate and private key and a stored notarytool profile. The certificate identity is visible in the distributed signature. Use an organization identity approved for public disclosure. Destroy the runner and Keychain after each job, including cancellations. See [GitHub’s runner guidance](https://docs.github.com/en/actions/reference/security/secure-use) and [Apple’s notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).
4. Configure the **distribution** environment with required reviewers, no self-approval, and protected version tags only. Set environment variables `STASHED_TEAM_ID`, `STASHED_SIGNING_ID` (the certificate’s 40-character SHA-1 fingerprint), `NOTARY_PROFILE` and `DISTRIBUTION_REPOSITORY` (owner/repository). Store `DISTRIBUTION_TOKEN` as an environment secret scoped to contents write on the distribution repository alone. Do not put signing material in Git.
5. Protect the distribution repository independently. Create a matching tag on a reviewed, data-free commit there. Do not mirror source commits or generate notes from private changes.

## Prepare a draft

Tag a reviewed main commit with a version such as `v1.0.0`. Dispatch **Prepare a signed draft** on that protected tag. Review the commit and approve the environment only after CI succeeds. The version comes from the tag and the build number from the workflow run.

The workflow builds from pinned package versions, stages the app, strips embedded build paths and checks every bundle path against `Scripts/release-files.txt`. It checks the permitted SQLCipher links and scans file contents for known seed strings, credentials and home paths. Review changes to the file list individually after dependency updates.

The signing job signs each component from the inside out and checks Developer ID, architecture, team, entitlements and Hardened Runtime. Only the verified ZIP goes to Apple for notarization. The ZIP contents must match the staged bundle byte for byte, with no extra files. After acceptance, it staples the ticket, packages the app again and checks the extracted copy with the scanner, signature verifier, stapler and Gatekeeper. The [draft release](https://cli.github.com/manual/gh_release_create) receives only `Stashed.zip` and `Stashed.zip.sha256`. No job publishes a release or uploads build logs or test artifacts.

## Final acceptance

Download the draft assets on a clean Mac. Run `shasum -a 256 -c Stashed.zip.sha256`, extract with Archive Utility, and run `xcrun swift Scripts/verify-launch.swift /path/to/Stashed.app` on a logged-in test desktop. Confirm first launch is locked and the sample switch is absent. Verify upgrade and recovery with an isolated test workspace. Publish manually only after review. If verification fails, leave the draft unpublished, investigate locally and prepare a new version. Revoke any exposed credential immediately.
