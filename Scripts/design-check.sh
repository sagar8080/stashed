#!/bin/sh
# Enforce the mechanical half of DESIGN.md:
#   1. every promised colour pairing meets its WCAG minimum in all four appearances;
#   2. no view outside App/DesignSystem uses a literal colour, font, tracking, gradient
#      or any other pattern the Floor forbids.
# Usage: Scripts/design-check.sh [--table]   (--table prints every role's hex and ratio)
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "==> palette contrast"
swiftc -O App/DesignSystem/Palette.swift Scripts/design-check/main.swift -o "$work/palette-check"
"$work/palette-check" "$@"

echo "==> design floor"
failed=0
rule() {
    # $1: what the rule forbids, $2: extended regular expression
    hits=$(grep -rnE --include='*.swift' "$2" App | grep -v '^App/DesignSystem/' || true)
    if [ -n "$hits" ]; then
        echo "$1:"
        echo "$hits" | sed 's/^/  /'
        failed=1
    fi
}
rule "Literal colour (name a role from Tokens.swift)" \
    'Color\((red|hue|white|\.sRGB|nsColor|cgColor):|Color\.(white|black|red|green|blue|orange|yellow|purple|pink|gray|grey|mint|teal|cyan|indigo|brown)\b|[(,: ]\.(white|black|red|green|blue|orange|yellow|purple|pink|gray|grey|mint|teal|cyan|indigo|brown)\b'
rule "Literal font size (use .role(_))" '\.system\(size:'
rule "System text style (use .role(_))" \
    '\.font\(\.(largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2)\)'
rule "Third weight (the system has regular and semibold)" \
    'fontWeight\(\.(medium|bold|heavy|black|light|thin|ultraLight)\)|\.bold\(\)'
rule "Tracked or capitalised label" '\.tracking\(|\.kerning\(|textCase\(\.uppercase\)'
rule "Gradient" 'Gradient|\.gradient\b'
rule "Raw spacing (use Space.x1 to Space.x12)" \
    '([sS]pacing: |\.padding\((\.[a-zA-Z]+, |\[[^]]*\], )?)[1-9][0-9]*(\.[0-9]+)?[,)]'
rule "Segmented picker (use Choice)" 'pickerStyle\(\.segmented\)'
rule "Plain button (use .pressable for a link or icon, .row for a row or card)" 'buttonStyle\(\.plain\)'
rule "Middle-dot string or glued arrow" '·|→|->"'

rule "Internal assistant message displayed as user-facing text" \
    'Text\((verbatim: )?(privacy\.display\()?(step\.sent|entry\.preview|item\.prompt|pending\.prepared.*request\.preview|preview\)\.font\(\.role\(\.code\))'

if [ "$failed" -ne 0 ]; then
    echo "Design check failed. DESIGN.md § The Floor explains each rule."
    exit 1
fi
echo "Design floor: no literal colours, fonts, extra weights, tracking, gradients, dot strings, raw spacing, segmented pickers or plain buttons outside App/DesignSystem."
