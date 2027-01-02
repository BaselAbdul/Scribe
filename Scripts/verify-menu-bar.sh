#!/bin/bash
# verify-menu-bar.sh: uses the real menu bar of the real app the way a hand does, twice: opened by
# hand, and opened by the Mac at login, without a window.
#
# The app has an identity, settings and a library of its own, with invented meetings in it, and
# hears two files and never a microphone. A second icon is in the menu bar for a minute.
#
#   Scripts/verify-menu-bar.sh [folder for pictures]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/scribe-menu.XXXXXX")"; trap 'rm -rf "$WORK"' EXIT
APP="$WORK/ScribePretend.app"
before="$(defaults export com.scribe.app - 2>/dev/null | shasum)"
# As fast as the real one, or what it costs could not be said, and with the parts that are only for
# testing. Built in a place of its own, so that nothing of it gets into a release.
SCRATCH="$PWD/.build/for-measuring"
swift build -c release --product Scribe --scratch-path "$SCRATCH" -Xswiftc -DDEBUG >"$WORK/build.log" 2>&1 || { grep error: "$WORK/build.log" | head -5; exit 1; }
CONFIG=debug APP="$APP" LAUNCH=0 Scripts/bundle.sh >"$WORK/bundle.log" 2>&1 || { tail -5 "$WORK/bundle.log"; exit 1; }
cp "$SCRATCH/release/Scribe" "$APP/Contents/MacOS/Scribe"
# A name of its own, or it would write into the settings of the real one.
plutil -replace CFBundleIdentifier -string com.scribe.pretend.app "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null
talk() { for _ in 1 2 3 4 5 6; do printf '%s [[slnc 1500]] ' "$1"; done; }
say -o "$WORK/you.aiff" "$(talk "Good morning. I have looked at the numbers. [[slnc 2500]] Yes, I will send the list today, before lunch. [[slnc 2500]] And what about the budget? [[slnc 3000]] Good, then we ship on Monday.")"
say -v Daniel -o "$WORK/others.aiff" "$(talk "[[slnc 2600]] Thank you. The client is waiting for it. [[slnc 2600]] Finance has not answered yet, I will ask them again tomorrow. [[slnc 2600]] Fine with me.")" 2>/dev/null || cp "$WORK/you.aiff" "$WORK/others.aiff"
for s in you others; do afconvert -f WAVE -d LEI16@48000 "$WORK/$s.aiff" "$WORK/$s.wav"; done
bad=0
for how in as-login by-hand; do
    # One after the other at the beginning, because both want the keys.
    [ "$how" = as-login ] || sleep 7
    extra=(); [ "$how" = by-hand ] || extra=(--as-login)
    # The way the Finder starts it, and behind everything that is being done.
    open -n -g -W --stdout "$WORK/$how.log" --stderr "$WORK/$how.err" "$APP" --args --pretend "$WORK/$how" --drive ${1:+--pictures "$1/$how"} --microphone-from "$WORK/you.wav" --call-from "$WORK/others.wav" ${extra[@]+"${extra[@]}"} &
done
for _ in $(seq 110); do [ -n "$(jobs -rp)" ] || break; sleep 1; done
pkill -f "$APP/Contents/MacOS/Scribe" && echo "it did not end by itself" || true
for how in as-login by-hand; do echo "-- $how"; cat "$WORK/$how.log"; grep -q "all good" "$WORK/$how.log" || { bad=1; tail -3 "$WORK/$how.err"; }; done
[ "$before" = "$(defaults export com.scribe.app - 2>/dev/null | shasum)" ] && echo "  pass  the user's own settings are as they were" || { echo "  FAIL  the user's settings have changed"; bad=1; }
defaults delete com.scribe.pretend.app >/dev/null 2>&1 || true
exit $bad
