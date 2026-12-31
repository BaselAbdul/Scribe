# S5 — Screen text capture: what ScreenCaptureKit and Vision actually do here

Measured on this machine on 10 September 2026. macOS 27.0 (build 26A5425a, a
beta), Apple M4, 11 GB free on a 94%-full volume.

Every number below came out of `Probe.swift`, `OCROnly.swift`,
`ComputeDevice.swift` and `BundleOCR.swift` in this directory. Build them with
`./build.sh` and `./bundle-ocr-test.sh`.

Nothing here plays audio. The whole feature is visual, which is why it was
possible to establish all of it while the speakers stayed muted.

---

> **Corrected after the fact.** Section 1 below records that the accurate
> recognition level does not work on this machine. That was true for several
> hours and then stopped being true, and the correction is section 1a. The
> original is kept rather than rewritten because the wrong conclusion is what
> the code was built to survive, and it is the reason the code survives it.
>
> Section 7 is the finding that ended up mattering most, and it was not on the
> list of things this spike set out to measure.

## 1. The accurate recognition level does not work on this OS build

This is the finding that shapes the feature, and it contradicts the plan it was
built to confirm.

```
accurate, rev 3, [en-US, hi-IN], correction  FAIL  e5rtError(
    "e5rt_execution_stream_operation_create_precompiled_compute_operation_with_options
     call failed", 13)
fast, rev 3, [en-US]                         OK    0.050 s  3 lines
```

`e5rt` is the Espresso 5 / Apple Neural Engine runtime, and the call that fails
is the one that builds a precompiled compute operation. It fails:

* at **every** revision — 1, 2 and 3 all report the same error;
* on **every** compute device — the request offers
  `MLNeuralEngineComputeDevice`, `MLGPUComputeDevice (Apple M4)` and
  `MLCPUComputeDevice` for `VNComputeStageMain`, and pinning the request to each
  in turn with `setComputeDevice(_:for:)` fails identically, so this is not the
  ANE being picked over something that works;
* through **both** Vision APIs — the old `VNRecognizeTextRequest` and the newer
  Swift `RecognizeTextRequest` (macOS 15+);
* in **both** process shapes — a bare command-line tool *and* a signed `.app`
  bundle launched through LaunchServices with a bundle identifier and an
  Info.plist. So it is not about how the process was started.

`VNDetectTextRectanglesRequest` succeeds and finds all three text regions, so
Vision itself is alive; it is specifically the recognition model that cannot be
loaded. There is no `com.apple.e5rt.e5bundlecache` directory under
`$TMPDIR`-adjacent caches, which is consistent with the model bundle never
having been compiled successfully.

**The cost of the first failure is 15.74 seconds.** Subsequent attempts in the
same process fail in 0.01 s, because Vision caches the failure:

```
accurate trial 1: failed after 15.74 s
accurate trial 2: failed after 0.01 s
accurate trial 3: failed after 0.01 s
```

That 15.7 s is why the shipped code probes the level **once, off the capture
path, on a background queue**, and uses `fast` until the verdict lands. Probing
per frame would have cost sixteen seconds of the first capture and retrying per
frame would have cost it forever.

An earlier version of the probe ran OCR on the stream's own sample-handler queue
and reported *one frame in 22 seconds*. That was not a capture failure: the
15.7-second accurate-level attempt was blocking every subsequent frame delivery.
The shipped code copies the frame and recognises it on a separate queue for this
reason.

### What that costs, in languages

| Level | Languages | Hindi / Devanagari | Urdu / Nastaliq |
|---|---|---|---|
| accurate (33) | `en-US, fr-FR, it-IT, de-DE, es-ES, pt-BR, zh-Hans, zh-Hant, yue-Hans, yue-Hant, ko-KR, ja-JP, ru-RU, uk-UA, th-TH, vi-VT, ar-SA, ars-SA, tr-TR, id-ID, cs-CZ, da-DK, nl-NL, no-NO, nn-NO, nb-NO, ms-MY, pl-PL, ro-RO, sv-SE, fi-FI, hi-IN, mr-IN` | yes | **no** |
| fast (6) | `en-US, fr-FR, it-IT, de-DE, es-ES, pt-BR` | **no** | **no** |

Urdu is absent from both. `ar-SA` and `ars-SA` are present at the accurate level
but target Naskh, and this user's Urdu is Nastaliq — a different calligraphic
tradition — so Arabic must not be offered as covering it.

So on this machine today, screen text is read in English and the five other
Latin-script languages, and **nothing else**. When the OS build gains a working
accurate model the same code picks it up and Devanagari starts being read, with
no change other than the probe's verdict.

## 1a. Correction: it was a one-time model build, not a broken model

The accurate level now works on this machine, in about **130 ms**, in every
process shape that previously failed — bare command-line tool included.

What actually happened is that the accurate model needs a one-time,
machine-wide build before it can be used, and until that build completes every
attempt fails with the `e5rt` error above after 15 to 30 seconds. Repeated
attempts across the tests in this directory eventually completed it. Once done
it is persistent and shared:

```
opaque 1800x800: OK in 28.66 s        # the process that finished the build
premultiplied 1800x800: OK in 0.13 s  # every process afterwards
```

Two wrong turns are worth recording, because both were plausible and both were
tested rather than assumed. Neither survived:

* *Vision needs a window-server connection.* No. With one attempt per process,
  `NSApplication` present and absent both failed at 14.8 s and 15.3 s.
* *Vision selects a model variant by image size.* No. A 64×32 image succeeded
  while an 1800×800 one failed, which looked decisive, but once the build had
  completed both sizes and both alpha formats worked. The apparent pattern was
  the build finishing, not the input.

The practical consequences are unchanged, which is the point:

* Probing off the capture path is still right, because the first attempt on a
  fresh machine still costs up to 30 seconds.
* Falling back to `fast` while the verdict is unknown is still right, because
  that is the state for the first half-minute.
* `recognise` still downgrades itself if a real frame fails, which is what makes
  all of the above a performance question rather than a correctness one.

**Devanagari is read.** So the interface's Hindi claim stands, and only the Urdu
limitation is real.

## 2. Non-Latin script fails safely, mostly

Measured at the `fast` level, which is what actually runs here:

| Input | Recognised as | Confidence |
|---|---|---|
| `Deadline: 14 November 2026` | `Deadline: 14 November 2026` | 0.500 |
| `तिमाही समीक्षा पूरी हुई …` | `QIT TS[ 63tt` | **0.300** |
| `یہ بہت اہم ہے …` (Nastaliq) | *nothing at all* | — |
| `The deadline is یہ اہم` | `The deadline is <51:` | 0.500 |

Three things follow.

* **Nastaliq produces silence, not nonsense.** That is the best available
  failure and it makes the interface's claim honest: Urdu on screen is not read,
  rather than read wrongly.
* **Devanagari produces Latin garbage at confidence 0.300**, while clean text
  sits at 0.500. The `fast` level quantises confidence coarsely, so a floor of
  0.4 separates the two exactly. That is where `minimumConfidence` comes from —
  it is calibrated against this measurement, not chosen for feel.
* **A right-to-left fragment inside an otherwise-good English line survives at
  0.500** (`<51:`). No confidence floor removes that, because the line really is
  mostly good English. It is a residual limit and the interface says so rather
  than claiming a clean filter.

## 3. A static window costs essentially nothing

`SCStream` on a single window at `minimumFrameInterval` of 1 s, over the Dock,
which was not changing:

```
21.0 s of capture
frames delivered: 21 (complete 1, started 0, idle 20, blank 0)
pixel buffer: 30474240 bytes per frame
process CPU: mean 0.0%, max 0.8%
```

Twenty of twenty-one frames arrived with `SCFrameStatusIdle` and no pixels at
all. This is the whole cost argument for the feature: a meeting screen that sits
on one slide for four minutes delivers four minutes of empty status frames, and
the measured CPU for that is zero.

## 4. The change detector suppresses nearly all the OCR

A 64-bit difference hash over a 9×8 luminance reduction, on a live window that
*was* changing:

```
capturing Cursor — Cursor Agents at 2560x1600, scale 2.0, 1 fps
frames delivered: 15 (complete 15, started 0, idle 0, blank 0)
frames past the hash threshold: 1 → 1 OCR runs
consecutive hash distances: [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
process CPU: mean 1.1%, max 2.3%
```

Fifteen delivered frames, one OCR pass. The hash is stable — a re-render of an
identical slide gives distance **0** — and it discriminates: three different
slides of the same deck gave distances of **11, 13 and 6** from their
predecessors. The lowest of those, 6, is why the shipped threshold is 4 rather
than 6: at 6 a genuine slide change was right on the boundary, and the text-level
deduplication behind it is what stops an over-eager threshold from producing
duplicate entries.

Hash cost via CoreImage's Lanczos scale was **33 ms** on a 2560×1600 frame,
which is the dominant per-frame cost and runs on the delivery queue. The shipped
implementation uses vImage instead.

## 5. OCR latency and output on real screen content

Capturing an actual editor window and recognising it:

```
OCR #1 in 0.086 s: 22 lines, 919 chars
```

and on the 1800×1120 synthetic slides, `mean 0.019 s, min 0.013, max 0.029`.
So a recognition pass is tens of milliseconds, against 15.7 seconds for the
accurate level's failure — three orders of magnitude apart, which is why the
probe exists.

Recognition of the synthetic English slides scored **similarity 1.000** against
the known input, character for character, including `412,000`, `2.1 percent` and
`14 November 2026`. The one English error across all of it was `traff ic` for
`traffic` — a spurious space, not a wrong word.

## 6. Two things that will waste an afternoon if forgotten

* **`CGS_REQUIRE_INIT`.** A process that has never connected to the window
  server dies inside `SCStream.init` with
  `Assertion failed: (did_initialize), function CGS_REQUIRE_INIT`. A bare
  `main.swift` has not connected. Creating `NSApplication.shared` and entering
  the run loop fixes it. The real app is an AppKit app and never hits this; the
  probe had to.
* **The frame buffers are recycled.** `SCStream` hands out buffers from a pool
  `queueDepth` deep and takes them back when the handler returns, so anything
  that outlives the handler — which OCR must — has to copy the pixels first.

## 7. The language *order* decides whether Hindi is read at all

The finding that changed the most code, and it was not on the list. Vision's
`recognitionLanguages` is not a set of languages it will accept — the **first**
one dominates, and the effect is total rather than marginal. Same image, same
accurate level, only the order changed:

| Order | English | Devanagari |
|---|---|---|
| `en-US, hi-IN` | 5 of 5 lines, every one at confidence 1.000 | `RORa aR MRA aRE ESIR` at 0.500 |
| `hi-IN, en-US` | 3 of 5 lines, mangled, 0.300–0.500 | character-perfect, at 1.000 |

So there is no order that reads both. English first loses Hindi *and* produces
nonsense confident enough to clear the 0.4 confidence floor — which is exactly
the "silently produce garbage" outcome the feature is not allowed to have. Hindi
first reads Hindi and wrecks the English, which is most of what is on a screen.

Worse, on a **code-switched** slide — two English lines, two Devanagari ones,
which is this user's normal case — the English-first pass returned two lines,
both at **1.000**, with the Devanagari simply absent. Not misread: missing. A
confident pass therefore says nothing at all about whether anything was dropped,
which is why the second pass is unconditional. An attempt at making it
conditional on confidence would have skipped it on precisely the screens it
exists for.

The answer is two passes and a merge resolved by **region**. Where both passes
read the same rectangle, the recogniser itself says which reading is the real
one — 1.000 against 0.500 — and where only one pass found anything, that is the
line the other pass missed. Measured on known slides through the shipping code:

```
all English      3 lines, all exact; pass 2's mangled duplicates discarded
all Devanagari   3/3 exact; pass 1's Latin nonsense discarded
code-switched    4/4 exact, in reading order
Urdu Nastaliq    nothing at all — no text invented
```

The second pass costs one extra recognition per *changed* frame, about 186 ms,
against a suppression rate above 90%. A second or two of CPU per hour of meeting
to avoid dropping half a slide.

## 8. What an hour of meeting actually costs

From the shipping code, via `ScribeScreenProbe`, against real windows:

```
Google Chrome window, 24 s          Cursor window, 30 s
frames delivered      12            frames delivered      15
recognition passes     1            recognition passes     1
suppression        91.7%            suppression        93.3%
fingerprint    7.3 ms mean          fingerprint   20.5 ms mean
recognition     186 ms              recognition    194 ms
CPU            1.15% of a core      CPU           1.67% of a core
text            128 KB/hour         text           109 KB/hour
resident memory  87 MB              resident memory 79 MB
```

Roughly **1 to 2% of one core, and about 100–130 KB of text per hour**. For
comparison, an hour of 1080p screen recording is a few gigabytes, on a volume
with 11 GB free.

Those two are slide-sized windows, and they are the optimistic end. A dense
full-size editor window, two passes over a screenful of small text, is an order
of magnitude worse:

```
recognition   1463 ms   (both passes, ~2800 characters read)
fingerprint   51.7 ms mean
CPU           9.8% of one core
text          493 KB/hour extrapolated
```

So the honest range is **1 to 10% of one core and 100–500 KB of text per hour**,
and where a meeting lands in it depends on how much text is on the screen rather
than on anything that can be tuned. The upper end is still an order of magnitude
short of being worth worrying about, and it is thousands of times smaller on disk
than recording the same hour as video. The number that keeps it there is the
suppression rate: 90% either way, because the cost is per *change*, and a slide
that stays up for four minutes is read once.

The fingerprint is the dominant per-frame cost and scales with window area —
7.3 ms for a Chrome window, 20.5 ms for a 2560×1600 one. It runs on the delivery
queue, which is why it uses vImage rather than CoreImage, and why the capture
interval defaults to two seconds.
