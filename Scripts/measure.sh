#!/bin/bash
# measure.sh — every measurement with one command.
#
#   Scripts/measure.sh hear [name]   words wrong, on recordings whose every word is known
#   Scripts/measure.sh read          what is found in invented meetings, against last time
#   Scripts/measure.sh judge         the same, with only the last question asked again
#   Scripts/measure.sh speed         how long pages take with a large library
#   Scripts/measure.sh all           one after the other
#
# The table is printed and added to docs/evaluation/results.md. Everything here is
# invented, so the results can be published. "read" needs Ollama and takes several
# minutes. Nothing touches the user's own library.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
LAB="${SCRIBE_LAB:-$HOME/Library/Application Support/Scribe/Evaluation/lab}"
MODELS="${SCRIBE_MODELS:-$HOME/Library/Application Support/Scribe/Models}"
RESULTS=docs/evaluation/results.md
VERSION="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist), $(git rev-parse --short HEAD)$(git diff --quiet HEAD -- Sources Deep || echo " with changes")"

keep() {   # keep <title>, the table on stdin
    local table; table="$(cat)"
    echo "$table"
    [ -f "$RESULTS" ] || printf '# Results\n\nWritten by `Scripts/measure.sh`, newest last. Everything measured here is invented.\n' > "$RESULTS"
    printf '\n## %s, %s, Scribe %s\n\n```\n%s\n```\n' "$1" "$(date '+%-d %B %Y %H:%M')" "$VERSION" "$table" >> "$RESULTS"
}

hear() {
    local name="${1:-now}"
    if [ ! -f "$LAB/gold.json" ]; then
        mkdir -p "$LAB" .build
        swiftc -O Scripts/make-test-meetings.swift -o .build/make-test-meetings
        .build/make-test-meetings "$LAB"
    fi
    (swift build -c release --product ScribeTxProbe 2>&1 | grep -E "error:" || true) &
    (cd Deep && swift build -c release 2>&1 | grep -E "error:" || true) &
    wait
    rm -f "$LAB/heard-$name.json"
    /usr/bin/time -l Deep/.build/release/scribe-deep gold --gold "$LAB" --library "$LAB/library" --models "$MODELS" --name "$name" 2> "$LAB/$name.log" \
        || { tail -5 "$LAB/$name.log"; exit 1; }
    { .build/release/ScribeTxProbe --gold-score "$LAB" "$name"
      awk '/real/ {printf "took %d s", $1} /peak memory footprint/ {printf ", at most %.1f GB of memory\n", $1/1e9}' "$LAB/$name.log"; } | keep "Hearing"
}

read_() {
    swift build -c release --product ScribeTxProbe 2>&1 | { ! grep -E "error:"; } || exit 1
    # Not "local": with it, the old bash on a Mac makes one word of the whole list.
    cases=(docs/evaluation/{screen-clutter,nothing-matters,roman-urdu,understanding-cases,hostile-cases,long-clean,long-badly-heard}.txt)
    local before=docs/evaluation/reading-baseline.json out=.build/reading.txt status=0
    .build/release/ScribeTxProbe --mind "${cases[@]}" $([ -f "$before" ] && echo "against=$before") record=.build/reading.json $REJUDGE > "$out" || status=$?
    grep -q "^gemma.*found" "$out" || { cat "$out"; exit 1; }
    grep -E "^== |^gemma|^LOST|TRAP|MISSED|OWNER|DATE" "$out" | keep "Reading"
    [ -f "$before" ] || cp .build/reading.json "$before"
    return $status
}

speed() {
    swift build --product Scribe 2>&1 | { ! grep -E "error:"; } || exit 1
    .build/debug/Scribe --stress 2>/dev/null | keep "Speed"
}

case "${1:-}" in
    hear)  hear "${2:-now}" ;;
    read)  REJUDGE="keep=.build/reading-kept.json" read_ ;;
    judge) REJUDGE="rejudge=.build/reading-kept.json" read_ ;;
    speed) speed ;;
    all)   hear; speed; REJUDGE="" read_ ;;
    *)     sed -n '2,13p' "$0"; exit 2 ;;
esac
