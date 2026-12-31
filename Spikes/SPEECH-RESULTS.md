# S1 / S2 — Speech framework spikes

Run on macOS 27.0 (26A5425a), Apple M4. Raw logs in `S1-S2-Speech/logs/`.

## S1 verdict: `mul_IN` does NOT code-switch. It transliterates to Latin.

Test clip: English → Urdu → English → Hindi, four `say` segments concatenated.
No Urdu system voice exists, so the Urdu segment was produced two ways: clip A
used the Hindi voice `Lekha` reading a Devanagari transliteration of
Urdu-register Hindustani, clip B used the Arabic voice `Majed` reading native
Nastaliq. The Hindi segment was native Devanagari read by `Lekha`.

Clip A transcript from the `mul_IN` transcriber:

```
Good morning. I want to discuss the project timeline with you today.
mujhe Aapse ek zaroori baat Karni Hai. Let me know if the numbers look
wrong to you. ye pustak bahut rochak hai aur mujhe aisi parna acha Laga.
```

Per-token script classification over all 41 tokens: `["Latin": 41]`.
**Distinct scripts in transcript: `["Latin"]`.** No Devanagari, no Nastaliq.

`selectedLocales` stayed `["mul_IN"]` before, during and after analysis. It
never expanded.

Confidence separates the two languages sharply, which is useful as a
language-detection signal even though the script never changes:

| Segment | Confidence range |
|---|---|
| English | 0.83 – 0.999 |
| Hindustani | 0.042 – 0.58 |

Clip B (native Nastaliq voice) was worse: the Urdu segment was dropped
entirely rather than transliterated, leaving only three of four segments.

### The finding that actually decides the architecture

Feeding the same clip to five different locales in five separate analyzers
produced **byte-identical output**:

```
mul_IN vs hi_IN: IDENTICAL      mul_IN vs bn_IN: IDENTICAL
mul_IN vs ur_IN: IDENTICAL      mul_IN vs ta_IN: IDENTICAL
hi_IN  vs ur_IN: IDENTICAL      bn_IN  vs ta_IN: IDENTICAL
mul_IN vs en_US: different      en_US  vs ta_IN: different
```

`ta_IN` is Tamil — a different language family from Hindi/Urdu — and it still
returns the same string. So on this OS build every Indic locale resolves to one
shared multilingual model that emits Latin transliteration, and the per-locale
identifiers are nominal rather than distinct models. Only `en_US` is genuinely
separate.

Consequences for the later transcription milestone:

1. Do not build a `mul_IN`-based script router. There is no script switching to
   route.
2. Urdu/Nastaliq output cannot come from the recogniser. `ScriptPreference`
   therefore has to drive a **post-processing transliteration** step
   (Latin → Nastaliq / Devanagari), not a recogniser hint. The setting is wired
   with `.urduNastaliq` as the default, which remains correct, but it will be
   implemented as transliteration.

   > **Correction, written after the transcription milestone shipped.** The
   > transliteration step was never needed and was never built. whisper.cpp
   > generates native script directly: `language = "ur"` emits Nastaliq and
   > `language = "hi"` emits Devanagari from identical audio, so the script
   > comes out of a second recogniser rather than out of a text transform.
   > `ScriptPreference` survived with its default intact but a different job —
   > it is now only the tiebreak for Hindustani whose register the evidence
   > cannot settle. What did carry over exactly as written is finding 3: the
   > shipping router is `en_US` plus one Indic-capable engine, with the
   > confidence gap deciding who owns each stretch.
3. Running hi_IN *and* ur_IN *and* mul_IN together is wasted compute — they are
   the same model. The useful ensemble is `en_US` + one Indic model, with the
   per-token confidence gap above used to decide which one owns each stretch.

### Asset cost

Installing `mul_IN` took **815 s** (13.6 minutes). Budget **~1.8 GB** for it.

Read that number carefully, because the raw delta understates it. S1 measured
the ASR asset store going from 1593.9 MB to 3031.3 MB, a 1437.4 MB delta, but
its "before" reading was already inflated: the earliest baseline probe, taken
while only the 9 English locales were installed, recorded **1242.4 MB**. Roughly
350 MB had therefore already been prefetched before S1 started its own
measurement, so the real English-only-to-`mul_IN` cost is **1788.9 MB**. Free
space fell only 351.8 MB during S1 for the same reason — the bytes were largely
on disk already.

The practical consequence for a first-run experience: a user who has never
touched dictation faces a ~1.8 GB download and something in the region of a
quarter hour before the multilingual model works at all, and the download is not
resumable in any way this spike could observe.

It is not a single-locale download. `installedLocales` went from 9 (English
variants only) to **38**, silently adding `bn_IN, es_*, fr_*, gu_IN, hi_IN,
it_*, ja_JP, kn_IN, ko_KR, ks_IN, mai_IN, ml_IN, mr_IN, ne_IN, or_IN, pa_IN,
pt_*, ta_IN, te_IN, ur_IN`. This is why S2 needed no further downloads.

## S2 verdict: one `SpeechAnalyzer` DOES host en + hi + ur

`bestAvailableAudioFormat(compatibleWith:)` now returns a real format. The
earlier `nil` was purely missing assets:

| Modules | Result |
|---|---|
| en_US alone | 16000 Hz, 1 ch, Int16, interleaved |
| hi_IN alone | 16000 Hz, 1 ch, Int16, interleaved |
| ur_IN alone | 16000 Hz, 1 ch, Int16, interleaved |
| en + hi + ur | 16000 Hz, 1 ch, Int16, interleaved |
| en + hi + ur + `SpeechDetector` | 16000 Hz, 1 ch, Int16, interleaved |

Each locale also offers an 8000 Hz variant. End to end with all three
transcribers in a single analyzer: `init(modules:)` succeeded with
`modules.count == 3`, then `prepareToAnalyze(in:)`,
`start(inputSequence:)` and `finalizeAndFinishThroughEndOfInput()` all
succeeded, and all three transcribers emitted results.

**One analyzer is enough. One analyzer per language is not required.**

Note for the capture layer: the analyzer wants **16 kHz mono Int16
interleaved**, whereas Scribe records 48 kHz Float32. Transcription will need an
`AVAudioConverter` down to 16 kHz Int16 — worth feeding from the mic track
directly rather than from the mixed file.

## Asset reservation API notes

- `AssetInventory.maximumReservedLocales` is 5, confirmed. Reserving a sixth
  throws `SFSpeechErrorDomain Code=11 "Too many allocated locales, 5 maximum"`.
- **`reserve(locale:)` returns "was newly reserved", not "succeeded."** Calling
  it twice for the same locale returns `true` then `false`, and the locale is
  reserved either way. Treating `false` as failure is a bug waiting to happen.
- `status(forModules:)` depends on reservation state: a locale reads
  `installed` while reserved and `supported` once released, even though it stays
  in `installedLocales` throughout. Do not use `status` alone to decide whether
  a download is needed.
- `assetInstallationRequest(supporting:)` returns `nil` when everything is
  already installed — that is success, not an error.
- One reservation was found **already leaked at startup** (`reservedLocales AT
  STARTUP: ["mul_IN"]`) from earlier exploration, which confirms these leak
  across processes and must be released on every path.

Exact signatures — several differ from what the plan assumed, including
`assetInstallationRequest(supporting:)` taking `[any SpeechModule]`, there being
no singular `selectedLocale`, `SpeechAnalyzer` being an actor, and confidence
living on `AttributedString` runs behind an opt-in attribute — are recorded in
`Spikes/S1-S2-Speech/FINDINGS.md`. Read that before writing the transcription
layer.

Final state after all spikes: `reservedLocales == []`, verified clean. 38
locales remain installed, and the ASR asset store sits at **3031.3 MB** with
~18 GB free. Nothing was deleted; removing the unused locales is left to the
user's discretion.
