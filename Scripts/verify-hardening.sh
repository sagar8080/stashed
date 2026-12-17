#!/bin/bash
# Offline. These programs generate synthetic inputs and have no workspace reader.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
stage=$(mktemp -d "${TMPDIR:-/tmp}/stashed-accounting.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
xcrun swiftc -swift-version 6 -O -whole-module-optimization -parse-as-library \
    Packages/FinanceCore/Sources/FinanceCore/*.swift Scripts/StressLedger.swift -o "$stage/stress"
"$stage/stress" "${1:-4000}"
