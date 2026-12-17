#!/bin/bash
# Synthetic checks only. No real credentials, Keychain, ledger, or upstream calls.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
stage=$(mktemp -d "${TMPDIR:-/tmp}/stashed-helper-check.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
trap 'exit 130' HUP INT TERM
for check in BankEngineChecks BankVaultChecks; do
    # File-based login keychains require the legacy interaction switch for silent reads.
    xcrun swiftc -swift-version 6 -warnings-as-errors -Wwarning DeprecatedDeclaration -parse-as-library BankHelper/Bank*.swift "Scripts/$check.swift" -o "$stage/$check"
    "$stage/$check"
done
Scripts/verify-bank-ipc.sh
