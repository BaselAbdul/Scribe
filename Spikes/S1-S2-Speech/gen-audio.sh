#!/bin/bash
# Generates the S1 code-switched test clips with the built-in `say` command.
#
# CAVEAT (important for interpreting S1): this machine has NO Urdu TTS voice.
# `say -v '?'` lists exactly one Indic voice (Lekha, hi_IN) and one Arabic-script
# voice (Majed, ar_001). Urdu is therefore approximated two ways:
#
#   Clip A (primary, acoustic proxy): the Urdu segment is spoken by Lekha (hi_IN)
#     from a DEVANAGARI transliteration of Urdu-register Hindustani. Urdu and
#     Hindi are acoustically near-identical -- they differ mainly in written
#     script and in Perso-Arabic vs Sanskritic vocabulary -- so this is a valid
#     acoustic proxy. It tests ACOUSTIC code-switching strongly, but tests
#     SCRIPT SELECTION weakly, since nothing in the audio marks "write this in
#     Nastaliq" other than the Perso-Arabic vocabulary itself.
#
#   Clip B (secondary): the same Urdu sentence spoken by Majed (ar_001) from
#     native Arabic-script Urdu text. Phonology is Arabic-accented rather than
#     native Urdu, but it is a genuinely different acoustic source.
#
# Output: 16 kHz mono Int16 LPCM WAVE, which matches
# SpeechAnalyzer.bestAvailableAudioFormat for en_US (16000Hz ch=1 Int16 lpcm).
# `say` cannot write little-endian PCM into an .aiff container ("fmt?"), so the
# WAVE container is required.

set -euo pipefail
cd "$(dirname "$0")"
mkdir -p audio logs

FMT=(--file-format=WAVE --data-format=LEI16@16000)

# --- exact sentence texts, in the required order EN -> UR -> EN -> HI ---
S1_EN_A="Good morning, I want to discuss the project timeline with you today."
S2_UR_DEVA="माफ़ कीजिए, मुझे आप से एक ज़रूरी बात करनी है।"
S2_UR_ARABIC="معاف کیجیے، مجھے آپ سے ایک ضروری بات کرنی ہے۔"
S3_EN_B="Let me know if the numbers look wrong to you."
S4_HI="यह पुस्तक बहुत रोचक है और मुझे इसे पढ़ना अच्छा लगा।"

{
echo "=== S1 test clip generation ==="
echo "date: $(date)"
echo
echo "Segment 1  lang=en  voice=Samantha (en_US)"
echo "  text: $S1_EN_A"
echo "Segment 2  lang=ur  voice=Lekha (hi_IN)  [PROXY: Devanagari transliteration of Urdu-register Hindustani]"
echo "  devanagari input fed to TTS: $S2_UR_DEVA"
echo "  intended Urdu / Nastaliq form: $S2_UR_ARABIC"
echo "  gloss: 'Excuse me, I need to discuss something important with you.'"
echo "Segment 3  lang=en  voice=Samantha (en_US)"
echo "  text: $S3_EN_B"
echo "Segment 4  lang=hi  voice=Lekha (hi_IN)  [Sanskritic register, native Devanagari]"
echo "  text: $S4_HI"
echo "  gloss: 'This book is very interesting and I enjoyed reading it.'"
echo
echo "Clip B segment 2 alternative  lang=ur  voice=Majed (ar_001)  [native Arabic script]"
echo "  text: $S2_UR_ARABIC"
} | tee logs/02-audio-manifest.log

say -v Samantha "${FMT[@]}" -o audio/seg1-en.wav      "$S1_EN_A"
say -v Lekha    "${FMT[@]}" -o audio/seg2-ur-deva.wav "$S2_UR_DEVA"
say -v Samantha "${FMT[@]}" -o audio/seg3-en.wav      "$S3_EN_B"
say -v Lekha    "${FMT[@]}" -o audio/seg4-hi.wav      "$S4_HI"
say -v Majed    "${FMT[@]}" -o audio/seg2-ur-arabic.wav "$S2_UR_ARABIC"

echo
echo "=== generated segments ==="
for f in audio/seg*.wav; do
    printf '%-28s %8s bytes  %s\n' "$f" "$(stat -f %z "$f")" \
        "$(afinfo "$f" | sed -n 's/.*estimated duration: \([0-9.]*\).*/\1s/p')"
done
