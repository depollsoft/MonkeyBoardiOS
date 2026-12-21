#!/usr/bin/env bash
# Score the checkout or an earlier revision against the same local fixtures.
set -euo pipefail
cd "$(dirname "$0")/.."

revision=""
if [[ "${1:-}" == --revision ]]; then
    revision="$(git rev-parse --verify --end-of-options "${2:?Supply a Git revision}^{commit}")"
    shift 2
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/monkeyboard-dictation.XXXXXX")"
cleanup() {
    rm -f -- "$work/benchmark" "$work/DictationCleaner.swift" "$work/DictationSpacing.swift" \
        "$work/DictationRepairs.swift" "$work/DictationEdits.swift" "$work/DictationPromptContext.swift"
    rmdir "$work"
}
trap cleanup EXIT

sources=()
for file in DictationCleaner DictationSpacing DictationRepairs DictationEdits DictationPromptContext; do
    if [[ -n "$revision" ]]; then
        # DictationEdits and DictationPromptContext were added after the original cleaner shipped.
        if [[ "$file" == DictationEdits || "$file" == DictationPromptContext ]] && ! git cat-file -e "$revision:Keyboard/$file.swift" 2>/dev/null; then
            continue
        fi
        git show "$revision:Keyboard/$file.swift" > "$work/$file.swift"
        sources+=("$work/$file.swift")
    else
        sources+=("Keyboard/$file.swift")
    fi
done

sdk="$(xcrun --sdk macosx --show-sdk-path)"
swiftc -O -swift-version 6 -sdk "$sdk" -target "$(uname -m)-apple-ios18.0-macabi" \
    -F "$sdk/System/iOSSupport/System/Library/Frameworks" -I "$sdk/System/iOSSupport/usr/include" \
    "${sources[@]}" Scripts/benchmark-dictation.swift -o "$work/benchmark"

echo "Text examples"
"$work/benchmark" Tests/DictationExamples.tsv "$@"
echo "Recorded speech transcripts"
"$work/benchmark" Tests/DictationSpeech.tsv --speech "$@"
