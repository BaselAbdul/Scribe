#!/bin/bash
# make-stability-audio.sh — clips that try to make the language router misbehave.
#
# The code-switched clip in make-codeswitch-audio.sh proves the router *can*
# switch. These clips probe the opposite property: that it does not switch when
# it should not. Acoustic language ID reacts to about a second of audio rather
# than to two finalised utterances, which buys latency and spends stability, so
# the stability has to be measured rather than assumed.
#
# Four clips, each aimed at a specific way the new hysteresis could fail:
#
#   longstray  A single Urdu word held far longer than the 0.74 s one in
#              stray.wav, with no pause around it. This is the honest hard case
#              for a duration-based guard: the guard says "at least a second of
#              voiced audio in the new language", and this is one word that
#              lasts about that long. Where it breaks is worth knowing exactly.
#   alternate  Language flipping every sentence, six times. The failure mode is
#              thrashing: committing, un-committing and re-committing so often
#              that the transcript is shredded regardless of which script is
#              momentarily right.
#   burst      Three separate one-word Urdu interjections inside continuous
#              English. Each is individually short; the question is whether
#              their evidence accumulates across the English between them.
#   nonspeech  Silence, a pure tone and broadband noise, then English. Language
#              ID over audio with no speech in it has no correct answer, so the
#              requirement is that it abstains rather than voting confidently.
#   noisebreak Urdu, then a tone, then broadband noise, then Urdu again. This is
#              the sharp version of the same question, and it exists because the
#              first measurement of `nonspeech` found something: whisper answers
#              "English" for audio it does not recognise, with a diffuse
#              posterior but a confident-looking renormalised margin. On a clip
#              that starts in English that mistake is invisible, because English
#              is already committed. Here it would drop the committed language
#              mid-sentence and romanise the rest of the passage.
#
# ACOUSTIC PROXY, same caveat as the code-switch clips: this machine has no Urdu
# TTS voice, so Urdu is the Hindi voice Lekha reading Urdu-register Hindustani
# transliterated into Devanagari. That is sound for the acoustics, which is what
# is being tested here, and it is stated because an acoustic detector is more
# sensitive to the substitution than a lexical one.

set -euo pipefail

OUT="${1:-/tmp/scribe-stability}"
mkdir -p "$OUT"
cd "$OUT"

FMT=(--file-format=WAVE --data-format=LEI16@48000)
GAP_MS=350

say_seg() { say -v "$1" "${FMT[@]}" -o "$2" "$3"; }

echo "==> generating segments"

# A long single Urdu word. `say`'s [[rate]] control stretches it without
# changing the phonetics, which is what makes it a test of duration rather than
# of pronunciation.
say -v Lekha "${FMT[@]}" -o long_ur.wav "[[rate 90]] ज़रूरी"
say_seg Samantha ls_en1.wav "The quarterly figures were reviewed by the finance team this morning and"
say_seg Samantha ls_en2.wav "everyone agreed the report is ready to send out tomorrow."

say_seg Samantha alt_en1.wav "Let us look at the timeline now."
say_seg Lekha    alt_ur1.wav "मुझे एक ज़रूरी बात करनी है।"
say_seg Samantha alt_en2.wav "That sounds reasonable to me."
say_seg Lekha    alt_ur2.wav "इस मुआमले पर ग़ौर कीजिए।"
say_seg Samantha alt_en3.wav "I will note that down."
say_seg Lekha    alt_ur3.wav "आप इजाज़त दीजिए।"

say_seg Samantha b_en1.wav "We reviewed the quarterly figures again this morning and"
say_seg Lekha    b_ur1.wav "ज़रूरी"
say_seg Samantha b_en2.wav "the finance team agreed with our conclusions, which was"
say_seg Lekha    b_ur2.wav "मुकम्मल"
say_seg Samantha b_en3.wav "so the report can go out tomorrow, and that is"
say_seg Lekha    b_ur3.wav "फ़ैसला"
say_seg Samantha b_en4.wav "the last item on the agenda for today."

say_seg Samantha ns_en1.wav "Good morning everyone, thanks for joining the call."
say_seg Samantha ns_en2.wav "Let us start with the project timeline."

say_seg Lekha nb_ur1.wav "इस मुआमले पर हमें मिलकर ग़ौर करना चाहिए और जल्द फ़ैसला करना चाहिए।"
say_seg Lekha nb_ur2.wav "मुझे उम्मीद है कि आप इजाज़त देंगे कि मैं ये काम मुकम्मल करूँ।"

python3 - "$OUT" "$GAP_MS" <<'PY'
import json, math, os, random, struct, sys, wave

out_dir, gap_ms = sys.argv[1], int(sys.argv[2])
os.chdir(out_dir)
RATE = 48000

def write_pcm(name, frames):
    w = wave.open(name, "wb")
    w.setnchannels(1)
    w.setsampwidth(2)
    w.setframerate(RATE)
    w.writeframes(frames)
    w.close()

def tone(seconds, hz=440, amplitude=0.25):
    return b"".join(struct.pack("<h", int(amplitude * 32767 * math.sin(2 * math.pi * hz * i / RATE)))
                    for i in range(int(seconds * RATE)))

def noise(seconds, amplitude=0.12):
    rng = random.Random(7)
    return b"".join(struct.pack("<h", int(amplitude * 32767 * (rng.random() * 2 - 1)))
                    for i in range(int(seconds * RATE)))

def silence(seconds):
    return b"\x00\x00" * int(seconds * RATE)

write_pcm("tone.wav", tone(2.5))
write_pcm("noise.wav", noise(2.5))
write_pcm("quiet.wav", silence(1.5))

def build(name, parts, gap=None):
    """Concatenates segments and records each one's true media-time span.

    `gap` overrides the default inter-segment silence, because two of these
    clips are specifically about what happens with no pause to lean on.
    """
    gap_seconds = (gap if gap is not None else gap_ms / 1000)
    out = wave.open(name + ".wav", "wb")
    out.setnchannels(1)
    out.setsampwidth(2)
    out.setframerate(RATE)
    t = 0.0
    spans = []
    for language, path in parts:
        w = wave.open(path, "rb")
        frames = w.getnframes()
        assert w.getframerate() == RATE, f"{path} is {w.getframerate()} Hz"
        out.writeframes(w.readframes(frames))
        w.close()
        spans.append({"language": language, "start": round(t, 3),
                      "end": round(t + frames / RATE, 3), "file": path})
        t += frames / RATE
        if gap_seconds > 0:
            out.writeframes(silence(gap_seconds))
            t += gap_seconds
    out.close()
    with open(name + ".json", "w") as f:
        json.dump({"clip": name + ".wav", "duration": round(t, 3), "spans": spans},
                  f, indent=2)
    print(f"  {name}.wav  {t:.2f}s  {len(spans)} spans")
    for s in spans:
        print(f"    [{s['start']:6.2f} -> {s['end']:6.2f}] {s['language']}")

# No gap at all around the long Urdu word: a duration-based guard must not be
# able to lean on a pause it will not always get.
build("longstray", [
    ("english", "ls_en1.wav"),
    ("urdu", "long_ur.wav"),
    ("english", "ls_en2.wav"),
], gap=0.0)

build("alternate", [
    ("english", "alt_en1.wav"), ("urdu", "alt_ur1.wav"),
    ("english", "alt_en2.wav"), ("urdu", "alt_ur2.wav"),
    ("english", "alt_en3.wav"), ("urdu", "alt_ur3.wav"),
])

build("burst", [
    ("english", "b_en1.wav"), ("urdu", "b_ur1.wav"),
    ("english", "b_en2.wav"), ("urdu", "b_ur2.wav"),
    ("english", "b_en3.wav"), ("urdu", "b_ur3.wav"),
    ("english", "b_en4.wav"),
], gap=0.0)

# `nonspeech` is labelled entirely English on purpose: the tone, the noise and
# the silence have no language, so the only committed language the router may
# ever hold on this clip is the one it started in.
build("nonspeech", [
    ("english", "quiet.wav"),
    ("english", "tone.wav"),
    ("english", "noise.wav"),
    ("english", "ns_en1.wav"),
    ("english", "ns_en2.wav"),
])

# Labelled Urdu throughout for the same reason: the tone and the noise have no
# language, so the committed language must stay Urdu across them. Any switch at
# all on this clip is a failure.
build("noisebreak", [
    ("urdu", "nb_ur1.wav"),
    ("urdu", "tone.wav"),
    ("urdu", "noise.wav"),
    ("urdu", "nb_ur2.wav"),
])
PY

echo "==> done: $OUT"
