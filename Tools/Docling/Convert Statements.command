#!/bin/sh
# Opened explicitly by the user from Finder or Terminal.
set -eu
tool_dir=$(CDPATH= cd -P -- "$(dirname -- "$0")" && pwd)
runtime=$tool_dir
has_runtime() {
    [ -x "$1/venv/bin/python" ] && [ -d "$1/models" ]
}
if ! has_runtime "$runtime"; then
    case "$tool_dir" in
        *.app/Contents/Resources/Docling)
            bundle=${tool_dir%/Contents/Resources/Docling}
            runtime="$(dirname -- "$bundle")/Docling" ;;
    esac
fi
if ! has_runtime "$runtime"; then
    runtime="$HOME/Library/Application Support/Stashed Docling"
fi
if ! has_runtime "$runtime"; then
    printf '%s\n' "The local Docling runtime is missing. Follow the one-time setup in $tool_dir/README.md." >&2
    exit 1
fi
if [ "$#" -eq 0 ]; then
    set -- --choose
fi
exec "$runtime/venv/bin/python" -IB "$tool_dir/extract_statement.py" --models "$runtime/models" "$@"
