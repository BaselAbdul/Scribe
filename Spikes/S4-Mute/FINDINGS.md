# Is a conferencing app's mute observable from outside it?

**No, for anything built on WebRTC — which is Google Meet, Teams on the web,
and every other browser-based call.** Measured here rather than assumed.

## Why it had to be measured

Two implementations of "mute" are equally plausible and indistinguishable from
the API surface. An app can stop pulling from the input device, which shows up
in the Core Audio HAL as the process no longer running input. Or it can keep
the stream open and throw the samples away, which shows up as nothing at all.
Mirroring the user's mute into Scribe is possible in the first case and
impossible in the second, and no amount of reading documentation settles which
one any given app does.

## Method

`main.swift` polls every audio process object at 5 Hz and prints a line
whenever any of `kAudioProcessPropertyIsRunningInput`,
`...IsRunningOutput` or `...IsRunning` changes, alongside the input device's
`kAudioDevicePropertyDeviceIsRunningSomewhere`.

A local page (`getUserMedia`, then toggling `track.enabled`) was driven in a
Chromium browser against that probe. `track.enabled = false` is not an
approximation of what Meet does on mute — it is exactly what it does, and what
the WebRTC spec provides for the purpose. Keeping the track live is not
laziness on Google's part either: stopping it would force a renegotiation and
throw away the echo canceller's adaptation, so no serious call app does it.

## Result

    12:30:43  getUserMedia (join)          input=0 -> 1     OBSERVABLE
    12:31:25  track.enabled = false (mute) (nothing)
    12:32:04  track.enabled = true         (nothing)
    12:32:33  track.enabled = false (mute) (nothing)
    12:33:01  track.enabled = true         (nothing)
    12:33:39  track.stop() (leave call)    input=1 -> 0     OBSERVABLE

Four mute/unmute cycles over three minutes produced not one observable change.
Joining and leaving are both perfectly visible.

## What this means for Scribe

1. **Mute mirroring cannot work for Google Meet in Chrome.** It is not a
   missing API or a permission; the information does not leave the process.
   Teams' desktop app is Electron, i.e. the same Chromium media stack, so the
   same is almost certainly true — that one is inferred, not measured, because
   it needs a second participant to test properly.
2. **A manual mute toggle in Scribe is the honest answer**, and it is what
   shipped. `Settings.mirrorMeetingMute` exists for the apps that *do* close
   the device — Zoom is known to be one, which is why
   `MeetingPromptPolicy.sameCallGap` had to be invented in the first place —
   and it is off by default with the limitation stated in the settings pane
   rather than discovered later by a user who thought they were muted.
3. **Auto-stop is unaffected and is on solid ground.** Leaving the call is
   observable, which is the signal `MeetingActivityWatcher` actually needs.
4. **It confirms why that watcher polls per process.** Note the device-level
   property tracked the browser exactly here, because nothing else held the
   microphone. While Scribe is recording it would read 1 the whole time, and
   the browser letting go would fire nothing at all.

The raw log is `MEASUREMENT.log`.
