# S3 — Process tap under a self-signed certificate

**Verdict: PASS.** A locally self-signed, non-notarised `.app` captures system audio
through a Core Audio process tap, with real (non-silent) samples.

Run on macOS 27.0 (build 26A5425a), Apple M4, Xcode 26.6, Swift 6.3.3.

## Evidence

```
bundle id      : com.scribe.s3probe
output device  : MacBook Air Speakers [BuiltInSpeakerDevice] id=81
AudioHardwareCreateProcessTap      -> 0        tapID=134
kAudioTapPropertyFormat            -> 0
tap format     : 48000.0 Hz, 2 ch, bits=32, flags=9, fmtID='lpcm', bytesPerFrame=8
AudioHardwareCreateAggregateDevice -> 0        aggID=135
AudioDeviceCreateIOProcIDWithBlock -> 0
AudioDeviceStart                   -> 0
IOProc callbacks     : 560
buffers per callback : 1
total float samples  : 573440
non-silent samples   : 110033
peak amplitude       : 0.29655966
```

`afplay /System/Library/Sounds/Ping.aiff` was looping during the 6 s window; the
110 033 non-silent samples and 0.297 peak are that playback. Silence would have
produced callbacks with zero non-silent samples, so this distinguishes "the
IOProc fires" from "the IOProc fires and actually carries audio".

Teardown in the order IOProc → aggregate device → tap returned `0` at every step.

## Tap format detail

`flags=9` = `kAudioFormatFlagIsFloat (1) | kAudioFormatFlagIsPacked (8)`.
`kAudioFormatFlagIsNonInterleaved (32)` is **absent**, so the tap delivers a
single **interleaved** stereo Float32 buffer (`buffers per callback : 1`,
`mBytesPerFrame = 8`). Consumers must de-interleave; do not assume one
`AudioBuffer` per channel.

## Signing: the designated requirement is stable, as intended

```
designated => identifier "com.scribe.s3probe" and certificate leaf = H"f2ab51e7491091ffa2ceeeda3583b8c8326d4127"
Authority=Scribe Local Signing
TeamIdentifier=not set
```

No cdhash appears in the requirement, so rebuilding changes `CandidateCDHash`
without invalidating the requirement. Confirmed across rebuilds: the cdhash went
`884a0549…` → `351332a8…` while the designated requirement stayed byte-identical.

## Surprise 1 — `swiftc` default target breaks LaunchServices

The first launch attempt failed with:

```
_LSOpenURLsWithCompletionHandler() failed with error -10825
```

`-10825` is `kLSIncompatibleApplicationVersionErr`. Cause: this toolchain's
default target is `arm64-apple-macosx28.0`, i.e. a *newer* OS than the one
running, so LaunchServices refuses the bundle. `LSMinimumSystemVersion` in
`Info.plist` is irrelevant here — the check is against the Mach-O
`LC_BUILD_VERSION` `minos`. Fix: pass `-target arm64-apple-macos14.4` explicitly.
This applies to the production SwiftPM build too.

## Surprise 2 — the system-audio prompt never fires, and the service name is wrong

The plan expected a TCC prompt for system audio. On this build there is none.

`tccutil` does not recognise the service name `SystemAudioCaptureRequests`:

```
SystemAudioCaptureRequests  => tccutil: Failed to reset ... approval status
AudioCapture                => Successfully reset AudioCapture approval status
ScreenCapture               => Successfully reset ScreenCapture approval status
SystemAudioCapture          => tccutil: Failed to reset ...
ScreenRecording             => tccutil: Failed to reset ...
```

The correct name is **`AudioCapture`**. Note `tccutil` reports "Successfully
reset" for services that have no stored record at all (it did so for
`Microphone`, which had never been granted), so success does not prove a record
existed — but "Failed to reset" does reliably indicate an unknown service name.

Two control experiments, both of which still captured real audio:

1. After `tccutil reset AudioCapture com.scribe.s3probe`, relaunching via `open`
   captured 520 callbacks / 173 923 non-silent samples with no prompt.
2. Executing `Contents/MacOS/S3Probe` **directly**, which makes the shell the
   responsible process and is exactly the case that is supposed to be denied,
   also captured 558 callbacks / 173 869 non-silent samples.

Conclusion: on macOS 27.0 (26A5425a) a **global** tap
(`stereoGlobalTapButExcludeProcesses: []`) with `muteBehavior = .unmuted` from a
non-sandboxed app is not TCC-gated. Responsible-process attribution does not
matter for this call on this build.

### Why the stable certificate still earns its place

- Microphone access *is* TCC-gated per bundle identifier, and that grant is what
  the stable designated requirement protects. Persistence is therefore verified
  against the microphone grant instead of the system-audio one.
- The permissive behaviour is specific to this OS build and to *global* taps.
  Per-process taps and future builds may well re-tighten it. Pinning the leaf
  certificate costs nothing and means a tightening does not turn into a
  re-prompt on every rebuild.
- `open` remains the correct launch path regardless, because it is what makes the
  microphone grant attach to Scribe rather than to the terminal.
