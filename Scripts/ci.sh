#!/bin/bash
# Keep compiler, fixture and test diagnostics on this disposable machine.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
[[ $(uname -m) == arm64 && $(xcodebuild -version) == "Xcode 27."* ]]
suite=${1:-all}
case "$suite" in
    all|app|release) xcrun -f metal >/dev/null ;;
    services|packages|cloud) ;;
    *) exit 2 ;;
esac
python3 Scripts/privacy-check.py
python3 Scripts/test-privacy.py
python3 Scripts/test-r2.py
if [[ "$suite" == all || "$suite" == app || "$suite" == packages || "$suite" == cloud ]]; then
    echo 'Checking design, packages, app and workspace lifecycle'
    args=("$suite")
    if [[ "$suite" != all ]]; then args=("--$suite"); fi
    Scripts/check.sh "${args[@]}" 2>&1 | python3 Scripts/ci-summary.py || { echo 'Checks failed. Run Scripts/check.sh locally for details.'; exit 1; }
fi
# The recovery check reuses Release objects. Neither job needs an app afterwards.
scratch=$(mktemp -d "${TMPDIR:-/tmp}/stashed-ci.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 130' HUP INT TERM
export STASHED_DERIVED="$scratch/ReleaseDerived"
if [[ "$suite" == all || "$suite" == services ]]; then
    echo 'Checking synthetic accounting invariants'
    Scripts/verify-hardening.sh >/dev/null 2>&1 || { echo 'Synthetic accounting verification failed.'; exit 1; }
    echo 'Checking the read-only bank helper, vault and local IPC'
    Scripts/verify-bank.sh >/dev/null 2>&1 || { echo 'Bank service verification failed.'; exit 1; }
    echo 'Checking compatibility with previously configured private relays'
    python3 -m venv "$scratch/python"
    "$scratch/python/bin/python3" -m pip install --disable-pip-version-check --no-cache-dir --only-binary=:all: -r Tools/Plaid/requirements.txt >/dev/null 2>&1 || { echo 'Bank test dependencies unavailable.'; exit 1; }
    (
        cd Tools/Plaid
        "$scratch/python/bin/python3" -B -m unittest test_server &&
        "$scratch/python/bin/python3" -B check_client.py
    ) >/dev/null 2>&1 || { echo 'Private bank service checks failed.'; exit 1; }
fi
if [[ "$suite" == all || "$suite" == release ]]; then
    echo 'Checking unsigned Release and bundle contents'
    Scripts/build-release.sh 2>&1 | python3 Scripts/ci-summary.py || { echo 'Release rehearsal failed. Run Scripts/build-release.sh locally for details.'; exit 1; }
    echo 'Verifying encrypted recovery after an interrupted write'
    Scripts/verify-intake.sh --recovery-only >/dev/null 2>&1 || { echo 'Recovery verification failed.'; exit 1; }
fi
echo 'Checks passed'
