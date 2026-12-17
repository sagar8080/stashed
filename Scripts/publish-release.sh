#!/bin/bash
# Explicit publication request from the Mac that built and checked the archive.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ -z ${CI:-} && -z ${GITHUB_ACTIONS:-} && $(git branch --show-current) == main ]]
[[ $# == 2 && $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $2 =~ ^[1-9][0-9]*$ ]] || {
    echo 'Usage: Scripts/publish-release.sh VERSION BUILD'; exit 2;
}
repo=sagar8080/stashed
tag="v$1"
sha=$(git rev-parse HEAD)
dir="build/distribution/$1-$2"
[[ -z $(git status --porcelain) && $(gh api "repos/$repo/commits/main" --jq .sha) == "$sha" ]]
test "$(gh api "repos/$repo/actions/workflows/ci.yml/runs?branch=main&event=push&head_sha=$sha" --jq '.workflow_runs[0].conclusion')" = success
built=$(cat "$dir/source.commit")
[[ $built =~ ^[a-f0-9]{40}$ ]]
git merge-base --is-ancestor "$built" "$sha"
git diff --quiet "$built" "$sha" -- App BankHelper Config Extensions ModelHelper Packages Resources Stashed.xcodeproj Tools/Docling LICENSE Scripts/build-release.sh Scripts/release-files.txt
# Hosted VMs cannot reliably perform Apple's on-device OCR. Require the full
# integrations suite on a real Mac before any tag or draft is created.
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
scratch=$(mktemp -d "${TMPDIR:-/tmp}/stashed-integration.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
swift test --package-path Packages/FinanceIntegrations --scratch-path "$scratch" >"$scratch/check.log" 2>&1 || {
    echo "Statement or Vision checks failed. Run the FinanceIntegrations suite locally."; exit 1;
}
for name in readsADrawnReceipt visionDocumentReadsHistoricSparseDebitAndCreditCellsFromAScan aTextPDFIsCheckedAgainstItsPageImages; do
    grep -Fq "$name() passed" "$scratch/check.log" || { echo "Missing Vision check: $name"; exit 1; }
done
python3 Scripts/privacy-check.py
gitleaks git --redact=100 --no-banner --log-opts=--all .
digest=$(shasum -a 256 "$dir/Stashed.zip" | awk '{print $1}')
[[ $(cat "$dir/Stashed.zip.sha256") == "$digest  Stashed.zip" ]]
STASHED_EXPECTED_BUILD="$2" Scripts/verify-download.sh "$dir/Stashed.zip" "$1" "$digest"
# Create only a new tag. Never update an existing version or attach other files.
gh api --method POST "repos/$repo/git/refs" -f ref="refs/tags/$tag" -f sha="$sha" --silent
gh release create "$tag" --repo "$repo" --verify-tag --target "$sha" --draft \
    --title "Stashed $1" --notes-file docs/release-notes.md "$dir/Stashed.zip"
gh workflow run release.yml --repo "$repo" --ref main -f version="$1" -f sha256="$digest"
