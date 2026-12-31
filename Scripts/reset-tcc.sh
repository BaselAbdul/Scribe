#!/bin/bash
# reset-tcc.sh — iteration helper.
#
# Revokes Scribe's privacy grants so the next launch re-prompts. Useful when
# testing the permission flow, and for proving that a rebuild+resign *keeps*
# the grant (reset, grant once, then rebuild and confirm no re-prompt).
#
# Microphone is scoped to com.scribe.app. SystemAudioCaptureRequests is
# ALSO scoped to the bundle id so this does not disturb Zoom/Teams/etc.

set -uo pipefail

BUNDLE_ID="${BUNDLE_ID:-com.scribe.app}"

# The system-audio TCC service is called `AudioCapture` on macOS 27.0
# (26A5425a). `SystemAudioCaptureRequests` is NOT a recognised tccutil service
# name on this build — it fails with "Failed to reset ... approval status" —
# so try the working name first and fall back for other OS versions.
for svc in AudioCapture SystemAudioCaptureRequests; do
  echo "==> tccutil reset $svc $BUNDLE_ID"
  if tccutil reset "$svc" "$BUNDLE_ID" 2>/dev/null; then break; fi
  echo "    (service name not recognised on this build, trying next)"
done

echo "==> tccutil reset Microphone $BUNDLE_ID"
tccutil reset Microphone "$BUNDLE_ID" || echo "    (failed)"

echo "==> tccutil reset SpeechRecognition $BUNDLE_ID"
tccutil reset SpeechRecognition "$BUNDLE_ID" 2>/dev/null || true

echo '==> Done. The next `open` of Scribe.app will re-prompt.'
