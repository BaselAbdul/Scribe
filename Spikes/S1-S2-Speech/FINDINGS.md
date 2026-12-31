# S1 / S2 speech spikes — findings

Throwaway research spikes. Combined into one directory (rather than
`S1-MulLocale/` + `S2-MultiAnalyzer/`) so that all `AssetInventory` locale
reservations are managed by one set of tools, including a standalone recovery
binary.

Machine: Apple M4, macOS 27.0 (26A5425a), Xcode 26.6, Swift 6.3.3.
SDK actually used: `MacOSX26.5.sdk`. All binaries built with
`-target arm64-apple-macos26.0`.

Everything ran as a **plain CLI binary executed directly**. No `.app` bundle,
no code signing, and no TCC grant was needed — on-device *file* transcription
does not require one. The `-10825` LaunchServices trap never came up.

## Build

```
./build.sh S1        # -> bin/s1
./bin/cleanup        # release every locale reservation (recovery tool)
```

`-parse-as-library` is required: a single-file `swiftc` invocation is otherwise
treated as top-level code and rejects `@main`.

| file | purpose |
|---|---|
| `Cleanup.swift` | releases **all** reservations; run this if anything crashes |
| `Probe.swift` | read-only "before" snapshot; reserves nothing |
| `gen-audio.sh` | generates the code-switched segments with `say` |
| `MakeClip.swift` | concatenates segments via `AVAudioFile` |
| `S1.swift` | mul_IN code-switching spike |
| `S2.swift` | one-analyzer-for-en+hi+ur spike |
| `Verify.swift` | control: per-locale transcription in *separate* analyzers |
| `ReserveProbe.swift` | reservation semantics; downloads nothing |

Raw logs are in `logs/`, numbered in execution order.

## S1 — does `mul_IN` code-switch?

**Yes acoustically, no orthographically.** `mul_IN` transcribes English and
Hindustani in a single pass without being told where the switch happens, but it
emits **Latin/romanized text only**. It never produced Devanagari or
Perso-Arabic script.

Transcript of clip A (EN → UR → EN → HI), all 40 tokens classified `Latin`:

```
Good morning. I want to discuss the project timeline with you today.
mujhe Aapse ek zaroori baat Karni Hai.
Let me know if the numbers look wrong to you.
ye pustak bahut rochak hai aur mujhe aisi parna acha Laga.
```

That it is *real* multilingual recognition, not luck, is shown by the `en_US`
control on the identical audio, which mangles the same segments at much lower
confidence:

| segment | `mul_IN` | conf | `en_US` control | conf |
|---|---|---|---|---|
| Urdu | `mujhe Aapse ek zaroori baat Karni Hai.` | 0.20–0.65 | `Mav kiji, Muchi, Abse, Ik, Zaroori, Baat, Karni, Hai.` | 0.09–0.58 |
| Hindi | `ye pustak bahut rochak hai aur mujhe aisi parna acha Laga.` | 0.33–0.82 | `Yeah, gustak bahot rochak, hey, or mujhe isi parna chalaga.` | 0.04–0.67 |

English confidence is 0.90–0.99 under `mul_IN`, i.e. English is **not**
degraded by using the multilingual locale.

`selectedLocales` stayed `["mul_IN"]` before, during (sampled every 8 chunks)
and after analysis. **It never expanded.** It only ever echoes back the locale
you constructed the transcriber with, so it is useless as a detected-language
signal.

### The bigger finding: all Indic locales are one model

`Verify.swift` transcribed the same clip with each locale in its **own**
`SpeechAnalyzer`, sequentially, to rule out any co-hosting artifact.
`mul_IN`, `hi_IN`, `ur_IN`, `bn_IN` and `ta_IN` all returned
**byte-identical** transcripts (212 chars); only `en_US` differed.

```
mul_IN vs hi_IN: IDENTICAL      mul_IN vs bn_IN: IDENTICAL
mul_IN vs ur_IN: IDENTICAL      mul_IN vs ta_IN: IDENTICAL
mul_IN vs en_US: different
```

So the Indic locale identifiers are **aliases for a single shared romanizing
multilingual model**. Requesting `hi_IN` or `ur_IN` does not select a
Hindi-specific or Urdu-specific model, and does not get you native script.

### Caveats

- **No Urdu TTS voice exists on this machine.** `say -v '?'` lists exactly one
  Indic voice (`Lekha`, hi_IN) and one Arabic-script voice (`Majed`, ar_001).
  The Urdu segment in clip A is `Lekha` reading a *Devanagari transliteration*
  of Urdu-register Hindustani. This is a sound **acoustic** proxy, but it means
  S1 tests **script selection only weakly** — nothing in the audio signals
  "write this in Nastaliq" beyond Perso-Arabic vocabulary.
- Clip B used `Majed` (ar_001) reading native Arabic-script Urdu.
  `mul_IN` **dropped that segment entirely** (no output between 3.96 s and
  10.38 s), while still handling the surrounding English and Hindi. Arabic-
  accented Urdu appears to fall outside the model.
- Because the romanization is identical across every Indic locale, the "one
  analyzer per language + language-ID router" design buys nothing for hi/ur:
  every route returns the same string. Native script would have to come from a
  romanized→Devanagari/Nastaliq transliteration step you own.

## S2 — can one `SpeechAnalyzer` host en + hi + ur?

**Yes.** The earlier `nil` was purely an "assets not installed" artifact.

Before install, `availableCompatibleAudioFormats` was **empty** for hi/ur/mul
and `bestAvailableAudioFormat(compatibleWith: [en,hi,ur])` returned `nil`
(`logs/01-probe-before.log`). After install every combination returns a format:

| modules | format |
|---|---|
| en_US alone | 16000 Hz, 1 ch, Int16, interleaved, `lpcm` |
| hi_IN alone | identical |
| ur_IN alone | identical |
| en+hi+ur | identical |
| en+hi+ur+`SpeechDetector` | identical |
| mul+en | identical |

Every locale offers exactly two formats, 8 kHz and 16 kHz, mono Int16 `lpcm`,
so they are trivially mutually compatible.

One analyzer with all three transcribers then ran end to end:
`init(modules:)`, `prepareToAnalyze(in:)`, `start(inputSequence:)` and
`finalizeAndFinishThroughEndOfInput()` all succeeded, and **all three
transcribers emitted results concurrently** from the same audio.

**Conclusion: one analyzer can host all three.** But per the S1 finding it is
pointless to host `hi_IN` and `ur_IN` together — they produced identical
output. The useful configuration is a single analyzer with `mul_IN` (Indic +
English) and optionally `en_US` for clean English, plus `SpeechDetector`.

## Reservation semantics (`ReserveProbe.swift`, no downloads)

Confirmed and pinned down exactly:

- `assetInstallationRequest(supporting:)` **does implicitly reserve** a locale
  that was not reserved beforehand. Five successive calls silently consumed all
  five slots; the sixth threw:
  `Error Domain=SFSpeechErrorDomain Code=11 "Too many allocated locales, 5 maximum"`.
- Explicit `reserve(locale:)` past the cap throws the same error.
- `reserve(locale:)` returns **"newly reserved", not "success"**: the first
  call returns `true`, a second call for the same locale returns `false` while
  the locale *is* reserved. Do not treat `false` as failure.
- `AssetInventory.status(forModules:)` depends on the reservation state:
  `en_US` reports `.installed` while reserved and `.supported` after release,
  even though it is in `installedLocales` throughout. **Use
  `SpeechTranscriber.installedLocales` to test installation**, not `status`.
- Reservations appear to be at least partly **process-lifetime scoped**:
  `mul_IN` was still held when S1 exited, yet read as released moments later
  from a new process. Worth confirming before relying on it — always release
  explicitly.

## Disk

Measured with `du -sk` on the asset store; the
`volumeAvailableCapacityForImportantUsage` numbers in the logs are unreliable
because they include purgeable space.

| item | size |
|---|---|
| ASR asset store before | 915 052 KB (894 MB) |
| ASR asset store after | 3 104 100 KB (3 031 MB) |
| **mul_IN asset bundle total** | **~2 138 MB (~2.1 GB)** |
| S2 downloads | **0 MB** (requests returned `nil`) |
| `ReserveProbe` downloads | 0 MB |
| spike sources + audio + binaries + logs | 2 512 KB (~2.5 MB) |

One `mul_IN` download took 815 s and expanded `installedLocales` from **9
(English only) to 38** — it unlocks 29 extra locales, including `hi_IN` and
`ur_IN`, in a single asset. That is why S2 needed no download at all.

Of the ~2.1 GB, ~700 MB had already been fetched by an earlier interrupted run
before this spike's `downloadAndInstall()` call, which itself accounted for
~1 437 MB. Free space went from ~17 GiB to ~15 GiB.

Still not installed: `de_AT`, `de_CH`, `de_DE`, `yue_CN`, `zh_CN`, `zh_HK`,
`zh_TW`.

## API corrections vs. the brief

- `assetInstallationRequest(supporting:)` takes `[any SpeechModule]`, **not**
  `[any LocaleDependentSpeechModule]`.
- There is no `selectedLocale` singular — only
  `selectedLocales: [Locale]`, a non-async, non-throwing property on
  `LocaleDependentSpeechModule`.
- `SpeechAnalyzer` is an **actor**, so `analyzer.modules` needs `await` even
  though the interface shows a plain getter.
- `init(modules:options:)` is **non-throwing**, so module incompatibility
  cannot surface at construction; it would appear at `prepareToAnalyze` /
  `start`.
- `isFinal` is not a member of `SpeechTranscriber.Result`; it comes from an
  extension on the `SpeechModuleResult` protocol.
- Per-token confidence is on `AttributedString` **runs**
  (`run.transcriptionConfidence`), not on results, and requires
  `attributeOptions: [.transcriptionConfidence]`.
- Useful extras not in the brief: `AVAudioFile`-based analyzer conveniences
  (`init(inputAudioFile:modules:...)`, `analyzeSequence(from:)`),
  `availableCompatibleAudioFormats` per module, and
  `bestAvailableAudioFormat(compatibleWith:considering:)`.

## Tooling notes

- `say` cannot write little-endian PCM into `.aiff` ("Opening output file
  failed: fmt?"). Use `--file-format=WAVE --data-format=LEI16@16000`.
- No `ffmpeg` or `sox`; `afconvert` cannot concatenate. `MakeClip.swift` does it
  with `AVAudioFile`.
- `AVAudioPCMBuffer.audioBufferList` is read-only; writing needs
  `mutableAudioBufferList`. Setting `frameLength` fixes up `mDataByteSize`.
- `String(format:)` with `%s` and a Swift `String` segfaults — it bridges as an
  object pointer. Use `%@` or interpolation.
- The MobileAsset download stages into
  `/System/Library/AssetsV2/downloadDir/` and only lands in the asset store at
  the end, so mid-download progress is invisible in the store's size.
  `request.progress` reported `completedUnitCount 0 / totalUnitCount 1`
  throughout and jumped 0% → 87% immediately, then crawled; treat
  `fractionCompleted` as very rough.
