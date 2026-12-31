#!/bin/bash
# make-guide.sh: turns docs/guide/guide.html into the PDF that people read.
#
# Chrome does it, because it keeps the text selectable, the links working and the
# headings readable aloud. It runs with a profile of its own and touches nobody's.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
[ -x "$CHROME" ] || { echo "error: Google Chrome is needed to make the PDF. Set CHROME to another Chromium."; exit 1; }
PROFILE="$(mktemp -d)"
trap 'rm -rf "$PROFILE"' EXIT
"$CHROME" --headless=new --disable-gpu --no-first-run --user-data-dir="$PROFILE" --no-pdf-header-footer \
    --generate-pdf-document-outline --virtual-time-budget=4000 \
    --print-to-pdf="$PWD/docs/Scribe_User_Guide.pdf" "file://$PWD/docs/guide/guide.html" 2>/dev/null
echo "wrote docs/Scribe_User_Guide.pdf"
