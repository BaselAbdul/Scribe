#!/bin/bash
# make-codeswitch-audio.sh — builds the code-switched clips the transcription
# verification runs against.
#
# ACOUSTIC PROXY, stated plainly because it bounds what these clips can prove:
# this machine has no Urdu TTS voice. `say -v '?'` lists exactly one Indic
# voice (Lekha, hi_IN) and one Arabic-script voice (Majed, ar_001). The Urdu
# passages are therefore Lekha reading a Devanagari transliteration of
# Urdu-register Hindustani. Urdu and Hindi are the same spoken language, so
# this is a sound proxy for the ACOUSTICS, and because the words used are
# Perso-Arabic (zaroori, muamla, faisla, ijaazat) it is also a fair test of the
# REGISTER lexicon.
#
# Majed was tried and rejected: whisper transcribed Arabic-accented Urdu as
# "محافج مجاہ سضرور بطرن", i.e. garbage, matching the earlier finding that
# Apple's model dropped the same audio entirely. Arabic phonology is too far
# from Urdu to be a useful proxy.
#
# What these clips DO establish, without needing a native speaker: that the
# router switches on the acoustic evidence with no manual input, and that the
# Urdu route produces genuine Nastaliq rather than romanized Latin.
#
# Each language block carries at least two sentences on purpose. The router
# commits a switch only after two consecutive agreeing utterances, so a
# one-sentence block could never commit one and the clip would be testing the
# wrong thing.

set -euo pipefail

OUT="${1:-/tmp/scribe-codeswitch}"
mkdir -p "$OUT"
cd "$OUT"

# 48 kHz so afplay feeds the system-audio tap at its native rate; the
# transcription path resamples to 16 kHz itself.
FMT=(--file-format=WAVE --data-format=LEI16@48000)
GAP_MS=350

EN1_A="Good morning everyone, thanks for joining the call today."
EN1_B="I want to walk through the project timeline before we talk about budget."

# Urdu register: zaroori, muamla, faisla, ijaazat, mukammal are Perso-Arabic.
UR_A="माफ़ कीजिए, मुझे आप से एक ज़रूरी बात करनी है।"
UR_B="इस मुआमले पर हमें मिलकर ग़ौर करना चाहिए और जल्द फ़ैसला करना चाहिए।"
UR_C="मुझे उम्मीद है कि आप इजाज़त देंगे कि मैं ये काम मुकम्मल करूँ।"

EN2_A="Let me know if any of those numbers look wrong to you."
EN2_B="I will send the updated spreadsheet after this meeting ends."

# Hindi register: pustak, prashn, vichar, uddeshya, nirnay are Sanskritic.
HI_A="यह पुस्तक बहुत रोचक है और मुझे इसे पढ़ना अच्छा लगा।"
HI_B="मेरा विचार है कि हमें इस प्रश्न पर निर्णय लेना चाहिए।"
HI_C="हमारा उद्देश्य पूर्ण रूप से स्पष्ट होना आवश्यक है।"

# A single Urdu word inside otherwise English speech. The committed language
# must NOT move for this: one stray word is exactly what the hysteresis exists
# to absorb.
STRAY_EN_A="We reviewed the quarterly figures again this morning."
STRAY_UR="ज़रूरी"
STRAY_EN_B="and the finance team agreed with every one of our conclusions."
STRAY_EN_C="So the report is ready to go out tomorrow afternoon."

say_seg() { say -v "$1" "${FMT[@]}" -o "$2" "$3"; }

echo "==> generating segments"
say_seg Samantha en1a.wav "$EN1_A"
say_seg Samantha en1b.wav "$EN1_B"
say_seg Lekha    ura.wav  "$UR_A"
say_seg Lekha    urb.wav  "$UR_B"
say_seg Lekha    urc.wav  "$UR_C"
say_seg Samantha en2a.wav "$EN2_A"
say_seg Samantha en2b.wav "$EN2_B"
say_seg Lekha    hia.wav  "$HI_A"
say_seg Lekha    hib.wav  "$HI_B"
say_seg Lekha    hic.wav  "$HI_C"
say_seg Samantha stray1.wav "$STRAY_EN_A"
say_seg Lekha    stray2.wav "$STRAY_UR"
say_seg Samantha stray3.wav "$STRAY_EN_B"
say_seg Samantha stray4.wav "$STRAY_EN_C"

python3 - "$OUT" "$GAP_MS" <<'PY'
import json, sys, wave, os

out_dir, gap_ms = sys.argv[1], int(sys.argv[2])
os.chdir(out_dir)

def build(name, parts):
    """Concatenates segments, recording each one's true media-time span.

    The boundary table is the ground truth the verification compares the
    transcript against, so it is emitted as JSON rather than being reasoned
    about after the fact.
    """
    first = wave.open(parts[0][1], "rb")
    params = first.getparams()
    rate = first.getframerate()
    first.close()

    out = wave.open(name + ".wav", "wb")
    out.setparams(params)
    t = 0.0
    spans = []
    for language, path in parts:
        w = wave.open(path, "rb")
        frames = w.getnframes()
        out.writeframes(w.readframes(frames))
        w.close()
        spans.append({"language": language, "start": round(t, 3),
                      "end": round(t + frames / rate, 3), "file": path})
        t += frames / rate
        out.writeframes(b"\x00\x00" * int(rate * gap_ms / 1000))
        t += gap_ms / 1000
    out.close()
    with open(name + ".json", "w") as f:
        json.dump({"clip": name + ".wav", "duration": round(t, 3), "spans": spans},
                  f, indent=2)
    print(f"  {name}.wav  {t:.2f}s  {len(spans)} segments")
    for s in spans:
        print(f"    [{s['start']:6.2f} -> {s['end']:6.2f}] {s['language']}")

build("codeswitch", [
    ("english", "en1a.wav"), ("english", "en1b.wav"),
    ("urdu", "ura.wav"), ("urdu", "urb.wav"), ("urdu", "urc.wav"),
    ("english", "en2a.wav"), ("english", "en2b.wav"),
    ("hindi", "hia.wav"), ("hindi", "hib.wav"), ("hindi", "hic.wav"),
])

build("stray", [
    ("english", "stray1.wav"),
    ("urdu", "stray2.wav"),
    ("english", "stray3.wav"),
    ("english", "stray4.wav"),
])
PY

echo "==> done: $OUT/codeswitch.wav and $OUT/stray.wav"
