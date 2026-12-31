#!/bin/bash
# gold.sh — make, correct and score the gold set.
#
#   Scripts/gold.sh export         pick 20 clips from your own meetings
#   Scripts/gold.sh edit [port]    correct them in a browser, on this Mac only
#   Scripts/gold.sh score [name]   compare a version of Scribe against them
#
# Everything lives outside the repository, because the clips are real meetings.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
GOLD="${SCRIBE_GOLD:-$HOME/Library/Application Support/Scribe/Evaluation/gold}"

case "${1:-}" in
    export) swift build --product ScribeTxProbe 2>&1 | tail -1
            .build/debug/ScribeTxProbe --gold-export "$GOLD" ;;
    edit)   [ -f "$GOLD/gold.json" ] || { echo "Nothing to correct yet. Run: Scripts/gold.sh export"; exit 1; }
            exec python3 -I Scripts/gold-server.py "$GOLD" "${2:-8765}" ;;
    score)  swift build --product ScribeTxProbe 2>&1 | tail -1
            .build/debug/ScribeTxProbe --gold-score "$GOLD" "${2:-today}" ;;
    *)      sed -n '2,8p' "$0"; exit 2 ;;
esac
