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

**Harder meetings, 2 January 2027.** Five more were invented: two of 36 minutes as untidy as real ones, one of them as
badly heard, one with 4,700 words on the screen, one in which nothing matters, and one in Roman Urdu. Found, and how many
other things were listed beside them:

| | 1.0.5 | 1.0.6 |
|---|---|---|
| Long and untidy | 10 of 12, 4 others | 11 of 12, 11 others |
| The same, badly heard | 0 of 12 | 8 of 12, 23 others |
| A crowded screen | not finished after 4 minutes | 3 of 3 in under a minute, 10 others |
| Nothing matters | | 2 others |
| Roman Urdu | | 9 of 10, 5 others |
| The six meetings above | 38 of 43 | 38 of 43 |

Everything in the badly heard one used to be refused, because its lines are long, and it was then said that nothing had been
decided. What is listed beside the real things is the next thing to work on: nearly half of all that is listed.

**Version 1.1.0, the same day.** Every finding gets a second opinion now, and what does not matter is folded away. What is
counted below is what is shown at first. Nothing is thrown away.

| | 1.0.6 | 1.1.0 |
|---|---|---|
| All meetings together, facts found | 84 of 96 | 82 of 96 |
| Promises found | 37 of 37 | 36 of 37 |
| Listed beside what was looked for | 73 of 157 | 30 of 111 |
| Wrong person, orders followed | 0 | 0 |
| The long one, 36 minutes | 4 minutes | under 3 minutes |

The same meeting read twice does not give quite the same list, and two facts more or less is within that. Of the 30 others,
7 are of no use to anybody. The rest are true, and were not on the list of what to look for.

**Two meetings that nothing was ever tuned on** (`unseen.txt`), read once: 14 of 15 facts, 4 of 4 promises, nobody and no day
wrong, 5 others, all of them true.

**A real meeting of 49 minutes**, of which only numbers were looked at: read in 16.6 minutes, with every minute accounted for
and 83 findings. That is still about 20 minutes for an hour. The aim was 8, and it was not met: a real meeting has much more
in it to find, and to check, than an invented one of the same length. 202 questions were asked, and 414 of the 1,000 seconds
went into the 163 short ones that check a single finding. That is where to look next.

**An earlier real meeting**, also in numbers only: 16 minutes, 436 lines, read in 5 minutes 18 seconds. 98% of its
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
