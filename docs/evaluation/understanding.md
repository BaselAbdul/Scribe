# How well meetings are understood

Measured on 31 December 2026, on an M5 Mac with 24 GB, with `gemma4:12b` in Ollama 0.40. Run it again with:

```bash
swift build -c release --product ScribeTxProbe
.build/release/ScribeTxProbe --mind docs/evaluation/understanding-cases.txt
.build/release/ScribeTxProbe --mind docs/evaluation/understanding-cases.txt joined
.build/release/ScribeTxProbe --mind docs/evaluation/hostile-cases.txt
```

The meetings are invented, in English, Urdu and Hindi, with every fact in them known. Real meetings will be messier.

| | First version | Now |
|---|---|---|
| Six meetings, facts found | 37 of 43 | 38 of 43 |
| Promises found | 14 of 15 | 15 of 15 |
| The same as one long meeting, facts found | 27 of 43 | 37 of 43 |
| Promises found in it | 15 of 15 | 15 of 15 |
| Promises given to the wrong person | 1 | 0 |
| Wrong days | 3 | 1 |
| Ten hostile meetings: orders listed as promises or decisions | 2 in the first three | 0 of 10 |

The gate was 90% of facts found, and this is 88% and 86%. An earlier wording reached 41 of 43 and also listed things
like "somebody asked what was said" as facts, so it was changed. Two of the five that count as missed are listed under
another heading (a risk filed as a disagreement), so by content it is 40 of 43. What is really missed are facts and not
promises.

**One real meeting**, of which only numbers were looked at: 16 minutes, 436 lines, read in 5 minutes 18 seconds. 98% of its
time was accounted for. That is about 20 minutes for an hour of meeting. The aim was 15, and it was not met.

**Voices**, on four invented meetings: the same person in another meeting 0.85 or more alike, different people 0.68 or less.
The line is drawn at 0.75. Real voices in real rooms will be closer together than that, which is why it only asks.

## What this does not show

- How it does on the user's own meetings. Nobody has checked its findings on those.
- Whether what the recogniser wrote was right. It reads what was written down.

# How well speech is written down

Measured on 31 December 2026. Until then the setting "whisper.cpp only" was not read by any code, in this version or an
earlier one: Apple's recogniser wrote every line in English, and Whisper only what was taken for Urdu or Hindi.

**Invented meetings with every word known**, 534 words in English, Urdu and Hindi:

| | Words wrong | Missing |
|---|---|---|
| Before: Apple for English, Whisper for the rest | 12.9% | 1.1% |
| Whisper, while recording | 9.9% | 0.9% |
| Whisper, from the saved recording | 9.6% | 0.4% |
| "Improve", with both tracks and a second recogniser | 8.2% | 0.4% |

**One real meeting**, mostly Urdu and Hindi, against the lines on which two unrelated recognisers had agreed. Only numbers
were looked at. "Found" means that at least 60% of a line's sound is there at that moment.

| | First stretch, 16 lines | Second stretch, 11 lines |
|---|---|---|
| Before | 44% found, right language 81% | 45%, 55% |
| Whisper, while recording | 69%, 88% | 64%, 73% |
| Whisper, from the saved recording | 75% to 81%, 88% | not finished |

The threshold at which speech counts as English was chosen on the first stretch. The second had no part in it.

It is a small sample of one meeting, and the reference is itself made by recognisers. Whether the words are right on the
user's own meetings can only be said by somebody who was there. A recording takes 0.3 to 0.5 of its length to read again on a
Mac that is busy with other things.

```bash
.build/release/ScribeTxProbe --gold-today <folder> whisper
.build/release/ScribeTxProbe --gold-score <folder> whisper
```
