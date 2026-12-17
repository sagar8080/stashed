# Reporting a security issue

Please report suspected vulnerabilities privately. If the repository’s **Security** tab offers **Report a vulnerability**, use that form. Otherwise contact the maintainer through your existing private channel. If neither is available, request a private contact route without describing the vulnerability in public.

Include the app version or source revision, macOS version, affected component, impact and steps to reproduce with invented data. Say whether the workspace was locked and which optional integrations were enabled.

Never send a ledger, recovery key, statement, token, password, Keychain export or unredacted diagnostic log. If a credential was exposed, revoke it through the issuing service. Keep sensitive evidence on your own device.

## Security boundaries

- [Workspace locking, encrypted storage and backups](docs/guide.md#local-storage-and-background-activity)
- [Bank helper and Plaid credentials](docs/plaid-security.md)
- [Local and cloud intelligence](docs/guide.md#intelligence)
- [Verification and known limits](docs/hardening.md)
- [Signing, notarization and distribution](docs/release.md)
