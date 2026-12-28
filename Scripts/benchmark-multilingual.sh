#!/usr/bin/env bash
# Build and run the multi-language typing and swipe benchmark harness for any language.
set -euo pipefail
cd "$(dirname "$0")/.."

revision=""
if [[ "${1:-}" == --revision ]]; then
    revision="$(git rev-parse --verify --end-of-options "${2:?Supply a Git revision}^{commit}")"
    shift 2
fi
if [[ $# -lt 2 ]]; then
    echo "Usage: Scripts/benchmark-multilingual.sh [--revision COMMIT] <lang|all|comma-list> <splits-dir-or-file> [options...]" >&2
    exit 2
fi
lang="$1"
input="$2"
shift 2

work="$(mktemp -d "${TMPDIR:-/tmp}/monkeyboard-multilang.XXXXXX")"
cleanup() {
    rm -rf "$work"
}
trap cleanup EXIT

source_dir=Keyboard
if [[ -n "$revision" ]]; then
    git archive "$revision" Keyboard | tar -xf - -C "$work"
    source_dir="$work/Keyboard"
fi
for f in "$source_dir"/*.txt "$source_dir"/*.bin; do
    [[ -f "$f" ]] && cp "$f" "$work/"
done

sdk="$(xcrun --sdk macosx --show-sdk-path)"
set_flags=()
if grep -q 'func calibratedMultilingual' "$source_dir/MultilingualCompletions.swift"; then
    set_flags=(-D HAS_MULTILINGUAL_CALIBRATION)
fi
Scripts/benchmark-swiftc.sh ${set_flags[@]+"${set_flags[@]}"} -j 6 -sdk "$sdk" -target "$(uname -m)-apple-ios18.0-macabi" \
    -F "$sdk/System/iOSSupport/System/Library/Frameworks" -I "$sdk/System/iOSSupport/usr/include" \
    "$source_dir"/*.swift Scripts/benchmark-multilingual.swift -o "$work/benchmark"

"$work/benchmark" "$lang" "$input" "$@" 2> >(grep -vF 'com.apple.TextInput.rdt' >&2)
