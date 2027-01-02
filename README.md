<p align="center">
  <img src="docs/images/banner.jpg" alt="Scribe. Every meeting, written down and understood." width="100%">
</p>

<p align="center">
  <a href="https://github.com/BaselAbdul/Scribe/releases/latest"><b>Download for Mac</b></a> &nbsp;·&nbsp;
  <a href="docs/Scribe_User_Guide.pdf"><b>The guide, with pictures</b></a> &nbsp;·&nbsp;
  <a href="PRIVACY.md"><b>Privacy</b></a> &nbsp;·&nbsp;
  <a href="#support-scribe"><b>Support Scribe</b></a>
</p>

Scribe listens to your meetings, writes down what was said in **English, Urdu and Hindi**, even
when they are mixed in one sentence, and tells you what came of it: what was decided, who
promised what, and what is still open.

It runs on your **Mac**, **iPhone** and **Apple Watch**. Everything happens on your own devices.
There is no account, no subscription and no server.

## Support Scribe

Scribe is free, and stays free. If it saves you time and you would like to give something back,
you can send any amount by bank transfer. Thank you.

<table>
<tr><td><b>Account title</b></td><td>BASEL ABDUL MAJID</td></tr>
<tr><td><b>Bank</b></td><td>HBL (Habib Bank Limited), Pakistan</td></tr>
<tr><td><b>IBAN</b></td><td>PK80 HABB 0018 5370 0001 5803</td></tr>
</table>

To copy the IBAN:

```text
PK80HABB0018537000015803
```

<sub>A donation is a gift. It buys nothing, and everybody gets the same app. Always take these
details from this page, <b>github.com/BaselAbdul/Scribe</b>, and from nowhere else. A ⭐ helps too.</sub>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/guide/images/today-dark.jpg">
  <img src="docs/guide/images/today.jpg" alt="The Today page: what is late, what is due, and your last meeting">
</picture>

## What it does

- **Lives in your menu bar.** One click to record, and [it shows what is going on](#in-your-menu-bar).
- **Writes it down.** Both sides of a call, in any app. Each language in its own letters.
- **Finds what matters.** A short summary in plain English, decisions, promises, open questions.
- **Proves it.** Under everything it found is a small button that plays the moment it was said.
  What nobody said is not shown.
- **Puts first what matters.** Small talk and what was probably misheard are folded away, never
  thrown away. You tell it what you care about, and it learns.
- **Fills in your notes.** Jot down "ask about budget". Afterwards it says what was said about it.
- **Remembers your promises.** Yours and other people's, from every meeting, in one list.
- **Answers questions.** "What did I promise this week?" gives the whole list, to tick off. "What did
  Rishi say about the budget?" And then: "When is it due?" It can find a moment even when the words
  were misheard.
- **Says who speaks.** You and the others while you talk, and each person by name afterwards.
- **Names your meetings.** After what they were about, when nobody else has.
- **Gets you ready.** Before a meeting it shows what is still open with the people who are coming.
- **Shows what it missed.** A strip under each summary shows every minute, and what became of it.
- **Shares when you want.** With people, or with Claude or ChatGPT. You press send.
- **Listens anywhere.** From your iPhone's Lock Screen, or from your Watch with your phone at home.

| A meeting, read | Every word |
|---|---|
| ![A summary with decisions and promises](docs/guide/images/meeting.jpg) | ![A transcript in English, Urdu and Hindi](docs/guide/images/transcript.jpg) |

## In your menu bar

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/guide/images/menu-bar-dark.jpg">
  <img src="docs/guide/images/menu-bar.jpg" alt="The menu bar panel three times: before a meeting, while recording, and after the AI has read it">
</picture>

The icon is Scribe's logo, and it is alive. While you record, its five bars move with the voices.

- **Before:** what is due today, or what is still open with the people of your next meeting. When a
  call begins, Scribe asks whether to record it.
- **While you record:** you are above the line and the others below it, with the last words that
  were said. Mark a moment, mute yourself, pause, or jot down a note.
- **When the call ends:** it says when it will stop, and **Keep Recording** keeps going.
- **Afterwards:** a coloured dot says that your meeting has been read. You see its name, what it came
  to, and what you promised, to tick off.
- **At any time:** ask a question, and hear the moment that proves the answer.

| | |
|---|---|
| **Option-click** the icon | Starts at once. Again: stops and saves |
| **Right-click** it | A short menu |
| **⌥⌘M**, in any app | Marks this moment |

<sub>All names and meetings in these pictures are invented.</sub>

## Get it

You need a Mac with an Apple chip and **macOS 26 or later**. 16 GB of memory or more is best.

1. Download the `.dmg` from [**Releases**](https://github.com/BaselAbdul/Scribe/releases/latest),
   open it, and drag Scribe onto **Applications**.
2. Open it. Your Mac says that it could not check Scribe. Press **Done**, then open
   **System Settings → Privacy & Security**, scroll down, and press **Open Anyway**.
   You do this once.
3. On the first page, press **Get Everything** (3.3 GB, to hear well) and **Get Ollama** (a free
   app that runs the model which reads your meetings, 7.7 GB). Meanwhile, try the sample meeting.

[The guide](docs/Scribe_User_Guide.pdf) shows each step with pictures.

<details>
<summary><b>Why does my Mac warn me?</b></summary>

Apple stamps an app as checked only when its maker pays for a yearly membership. Scribe is free
and does not have that stamp. It is signed with a certificate made by its author, Basel
AbdulMajid, all of its code is here to read, and every release lists its SHA-256 so that you can
check your download.
</details>

> [!IMPORTANT]
> **Tell people that you are recording.** In many places the law says that everybody has to
> agree first. You are responsible for that. See [LEGAL.md](LEGAL.md).

## iPhone and Apple Watch

Scribe is not in the App Store. You put it on your own iPhone from your Mac:

1. Install [Xcode](https://apps.apple.com/app/xcode/id497799835), open it, and sign in with your
   Apple ID under **Settings → Accounts**. A free one will do.
2. Get the code, connect your iPhone with a cable, and unlock it.

   ```bash
   git clone https://github.com/BaselAbdul/Scribe.git && cd Scribe
   ```
   ```bash
   Scripts/ios-install.sh
   ```
3. On the Mac, open **Settings → Intelligence → Pair iPhone…** and point your iPhone at the code.

`Scripts/install.sh check` tells you which version your Mac, iPhone and Watch have.

With a free Apple ID the app works for 7 days and then has to be renewed. That is Apple's rule.
`Scripts/ios-install.sh --install-weekly-job` lets your Mac do it, twice a week, while your iPhone
is near. You need iOS 26 and watchOS 26.

## How well does it work?

Measured on test meetings in which every word is known:

| | Words that came out different |
|---|---|
| English, Urdu and Hindi, in eight kinds of meeting | **4 in 100** |
| Clear English | 2 in 100 |
| A noisy café | 6 in 100 |
| Ten minutes in which nobody spoke | no invented words |

After a one-hour meeting, listening again takes about 15 minutes and reading it about 20, on the
Mac it was measured on, an M5. Both wait while you record, and when the battery is low. **Check names and numbers before you rely on
them.**

**What it cannot do:** record the other side of a call on an iPhone (iOS does not allow it), read
Urdu from the screen, or tell people apart perfectly.
[The full list](docs/REFERENCE.md#what-scribe-cannot-do) is long and honest.

## Privacy

Nothing leaves your devices unless you send it. No account, no tracking, no analytics.
[PRIVACY.md](PRIVACY.md) lists everything that can ever leave, and when.

## Build it yourself

You need Xcode 27 (it is made with 27.3) and a Mac with an Apple chip.

```bash
git clone https://github.com/BaselAbdul/Scribe.git && cd Scribe
```
```bash
Scripts/make-cert.sh
```
```bash
Scripts/bundle.sh
```

The first script makes a free signing certificate, so that macOS remembers your permissions. The
second builds, signs and opens `Scribe.app`. Run the tests with `swift test`.

<details>
<summary><b>How the code is laid out</b></summary>

| | |
|---|---|
| `Sources/ScribeAudio` | Recording, and getting back what an interrupted recording left |
| `Sources/ScribeTranscribe` | Whisper, Apple's recogniser, and deciding the language |
| `Sources/ScribeMind` | Asking the local model, and checking its answers |
| `Sources/ScribeInsight` | Findings, promises, search, and what may be shared |
| `Sources/ScribeUI`, `ScribeApp` | The design, and the Mac app |
| `Sources/ScribeLink` | The encrypted link between iPhone and Mac |
| `Deep` | The second listen: several recognisers, voices, echo |
| `iOS` | iPhone, Watch, widgets and Lock Screen |

</details>

## More

[The guide](docs/Scribe_User_Guide.pdf) · [Everything in detail](docs/REFERENCE.md) ·
[What changed](CHANGELOG.md) · [Helping](CONTRIBUTING.md) · [Security](SECURITY.md) ·
[How we treat each other](CODE_OF_CONDUCT.md) · [Legal](LEGAL.md) ·
[What Scribe is built on](THIRD_PARTY_NOTICES.md)

## Licence

Copyright © 2026 **Basel AbdulMajid**. Free to use, change and share under the
[MIT licence](LICENSE).
