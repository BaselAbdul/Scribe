# Scribe, in full

Scribe records your meetings, writes down what was said, and tells you what came
of them: what was decided, what you promised, and what is still open.

It runs on your Mac, your iPhone and your Apple Watch. The sound never leaves
your own devices. There is no account, no subscription and no server.

This is the long version: everything Scribe does, why it does it that way, and what
it deliberately does not do. To learn to use it, start with
[the guide](Scribe_User_Guide.pdf), which is short and has pictures.

---

## Contents

- [What Scribe is](#what-scribe-is)
- [The three apps](#the-three-apps)
- [Setting up the Mac](#setting-up-the-mac)
- [Setting up the iPhone and Apple Watch](#setting-up-the-iphone-and-apple-watch)
- [The first five minutes](#the-first-five-minutes)
- [Your meetings, read for you](#your-meetings-read-for-you)
- [Recording](#recording)
- [Transcription](#transcription)
- [Working with recordings](#working-with-recordings)
- [Settings worth understanding](#settings-worth-understanding)
- [Privacy, and where your data lives](#privacy-and-where-your-data-lives)
- [What Scribe cannot do](#what-scribe-cannot-do)
- [Troubleshooting](#troubleshooting)
- [Maintenance](#maintenance)

---

## What Scribe is

Scribe is a recorder for meetings and conversations, built around three ideas.

**It is local.** Recording, transcription, search, export and storage all
happen on your own hardware. Your recordings live in `~/Documents/Scribe` on
the Mac and in Scribe's own Documents folder on the iPhone, where the Files app
can reach them. Nothing is uploaded by itself. What can leave, when, and how
to stop it, is listed in full in [Privacy, and where your data
lives](#privacy-and-where-your-data-lives).

**It is free, and it stays free.** There are no accounts, no subscriptions and
no paid tier. The parts of Scribe that would need money — an Apple Developer
Program membership, an OpenAI API key, a sync server — were designed around
rather than deferred. Where that costs you something, this guide says so.

**It is honest about what it cannot do.** A recorder that quietly captures half
a meeting is worse than one that says it captured half a meeting. Scribe labels
its own limits in the interface: a transcript from a mixed track says it cannot
tell speakers apart, an iPhone recording says it is microphone-only, and a
recording with a gap in it says where the gap is and why.

Scribe is built for conversations that move between English, Urdu and Hindi. It
switches languages by itself, mid-sentence, and writes Urdu in Nastaliq and
Hindi in Devanagari rather than in Latin letters.

---

## The three apps

**The Mac does everything.** It records both sides of a call as separate tracks,
notices when a meeting starts, reads slides off the screen, improves transcripts,
and reads your meetings to find what matters.

**The iPhone listens in the room**, from the Lock Screen, the Action button or
Control Centre, without being unlocked or opened. It shows you every meeting with
what was decided and promised, once your Mac has read it.

**The Apple Watch listens by itself**, with its own microphone. One touch starts it.
Your iPhone can be in your bag, in another room, or at home. What it hears is kept
safe on the Watch until your iPhone has it.

| | Mac | iPhone | Apple Watch |
|---|---|---|---|
| Records the room | Yes | Yes | Yes |
| Records the other side of a call | Yes | Not possible on iOS | No |
| Starts in one touch | Menu bar, or by itself | Lock Screen, Action button, Control Centre, Siri | Watch face, Control Centre, Action button, Siri |
| Stops by itself after a time you choose | Yes | Yes | Yes |
| Marks a moment | Yes, ⌥⌘M anywhere | Yes | Yes |
| Writes down what was said | Yes, as it is spoken | Afterwards, or your Mac does it | Your iPhone or Mac does it |
| Finds what was decided and promised | Yes | Shows what your Mac found | No |
| Ask a question about your meetings | Yes | Search | No |

---

## The first five minutes

0. The first time, **Today** has a box called **Get Scribe ready**. Press **Get Everything**
   for Whisper and the models for careful listening, 3.3 GB in all, or **Download** and **Skip**
   one by one. Then press **Get Ollama** for the app that runs the model which reads your
   meetings. When it is open, come back and press **Download**: 7.7 GB, and nothing to type. While that loads, try the **sample meeting**:
   everything in it can be played, ticked and asked about, and one press removes it.
1. Open Scribe on your Mac and press **Record** when a meeting starts.
2. Press **Stop** when it ends. It is the same button, in the same place.
3. Come back in a few minutes. **Today** shows what you owe. **Meetings** shows the
   meeting, with a short summary at the top.

For the summary, Scribe uses a model that runs on your Mac in a free app called
Ollama. **Settings, Intelligence** tells you whether it is ready, and what to do if
it is not.

To bring in your iPhone and Watch: **Settings, Intelligence, Pair iPhone**, and
point your iPhone's camera at the code.

---

## Your meetings, read for you

### What Scribe finds

A few minutes after a meeting ends, Scribe has read it on your Mac. The meeting's
page then shows, in this order: a short summary, your notes, what the meeting was about
part by part, what you promised, what others promised, what was decided, open questions,
risks, disagreements, facts worth knowing and ideas.

**What matters comes first.** The model goes over its own list once more and puts every
finding in one of three places: worth your time, a smaller thing, or probably misheard. The
last two are folded at the end of the page and are never thrown away. Your own promises,
promises with a day, and risks are never called small. **This Matters**, in a finding's **…**
menu, brings one back, and **Not Important** puts one away. Scribe learns from both. Settings,
Intelligence has a button that makes it forget.

**Every finding shows the words that prove it**, with the time and a button that
plays them. This is the most important thing about Scribe. A model makes mistakes,
so each finding is checked by ordinary code against what was really said, and one
whose words were never said is thrown away. Days are worked out from the words as
well: "by Friday" becomes a date, and "kal", which can mean yesterday or tomorrow, is
shown with "day not clear".

**A rim of colour means the AI on your Mac wrote it**, or that you can ask it something
there. Everything else in Scribe is in the colours of its logo, so the two are never
confused.

**The summary is in English, all of it**, whatever was spoken. A line said in Urdu or
Hindi is shown translated, and the button plays it as it was said. The words themselves,
in their own letters, are under **Transcript**. A summary that was made before Scribe did
this is put into English when you open it, or in the background, whichever comes first.

**The strip under the summary is the whole meeting**, minute by minute. A tall dark bar is
understood, a short grey one is small talk, and an outline is speech that was not clear
or not read. If something might be missing, you can see where.

Reading takes up to a third of the length of the meeting. It waits for you to finish
recording, stops at once if you start again, and waits for the charger if the battery
is under 30%. It also waits, for half an hour at most, while other apps need the memory.

### When something was not clear

If a line was hard to hear and something rests on it, the page says so. Press
**Settle It**: each moment plays, you press 1, 2 or 3 for what was said, or type it.
The summary is put right, and your words are kept even if the meeting is written down
again.

If a finding is wrong, open its **…** menu and choose **This Is Wrong**. You can undo it.

### Today and Promises

**Today** opens with what is late and what is due. **Promises** has everything anybody
has promised in any meeting: yours, other people's, ones that have gone quiet, and
ones that are done. A promise repeated the next week is one promise with two proofs.

**Add Reminder** on a promise puts it in Apple's Reminders. Nothing is added until you
press it, and Settings lists everything Scribe has done with a way to undo it.

Before a meeting in your calendar, Today also shows what is still open with the people who
are coming, and what you said to each other last time.

### Your notes

While you record, there is a line under the clock to type in, on the Mac and on the iPhone. A
few words are enough: "ask about budget". When the meeting has been read, Scribe writes under
each note what was said about it, with the moment to play, or says that nothing clear was said.
What you noted is never folded away as small. Notes are kept in a file of their own beside the
recording, `notes.json`, and are never part of the transcript.

### Ask

Type a word to find it, or ask a question and press Return. Answers come only from
your meetings, and each sentence has its proof under it. A word finds itself in Roman,
Urdu and Hindi letters: "zaroori" finds ضروری and ज़रूरी.

A question may name a person or a time: "What did Rishi promise last week?" Then only those
meetings are looked at. After an answer you can go on asking: "And when is it due?"

**Search by meaning** is a small model (0.9 GB) that you can add on the Ask page. It compares the
sound of what was said with what you ask, and so finds a moment even where the words were written
down wrong. When an answer is not enough, **Listen for It** looks that way in meetings that have
not been prepared yet.

### Spotlight, Siri and Shortcuts

Spotlight finds your meetings by name and your open promises. It gets the short summary and
never what was said. You can turn it off in Settings, Intelligence. Shortcuts and Siri can start
and stop a recording, ask your meetings a question and give you the last summary: "Record this
meeting with Scribe."

### Naming people

Scribe tells voices apart and calls them Speaker 1, Speaker 2 and so on. Click one to
say who it is. If you turn on **Recognise people I have named** in Settings, it will
ask "Is this Rishi?" next time. That keeps a voice print on your Mac, which is personal
data about that person, so it is off until you choose it.

Without that, Scribe still makes suggestions from what was said: somebody was called by name just
before they spoke, or introduced themselves. It shows the line it got the name from, and you
decide. With a calendar event, the names of the people invited are tried first.

---

## Setting up the Mac

Scribe needs a Mac with an Apple chip. It records on macOS 14.4 or later, but
use macOS 26 or later: the live preview, the improving of transcripts and the glass
all need it, and it is what Scribe is tested on. The model that reads meetings is
happiest with 16 GB of memory or more.

### Installing

Download the disk image from
[Releases](https://github.com/BaselAbdul/Scribe/releases/latest), open it, and drag
Scribe onto Applications. **The first time only**, macOS says that it could not check
Scribe. Press **Done**, open System Settings, then **Privacy & Security**, scroll down,
and press **Open Anyway**.

The extra step exists because Apple runs a paid notarisation service and Scribe
is not notarised. The warning is about the missing stamp, not about anything the
app has done. You do it once per Mac.

If you are building from the repository instead:

```
Scripts/make-cert.sh      # once: creates a free, self-signed signing identity
Scripts/bundle.sh         # builds, signs, and launches Scribe.app
```

`make-cert.sh` matters more than it looks. macOS stores permission grants
against a binary's *designated requirement*, and an ad-hoc signature derives
that from a hash which changes on every build — so every rebuild would orphan
your microphone permission. A stable certificate pins the requirement to the
certificate instead, and the grant survives rebuilds. It costs nothing and
involves no Apple Developer Program membership.

### Permissions

Scribe asks for two things, and they live in two different places in System
Settings.

**Microphone**, under Privacy & Security → Microphone, records your own voice.

**Screen & System Audio Recording**, under Privacy & Security, records the audio
your Mac is playing — which is everyone else on a call. It is a separate grant
from the microphone, and macOS files it separately. macOS treats recording the
screen and recording system audio as one permission, so this is also the grant
that [Reading the screen](#reading-the-screen-mac) needs; Scribe asks for it at
the point you switch that on, not before.

Open **Settings → Permissions** to see the state of both. The
system-audio grant has no API to query, so Scribe probes it by creating a real
process tap and immediately destroying it — the same call the recorder makes,
so the answer is authoritative rather than inferred. On some macOS builds no
prompt appears for system audio at all and the probe succeeds outright. Where it
fails, Scribe says so and offers a link straight to the right settings page.

Two things are worth knowing. macOS only re-reads a changed grant when the app
is relaunched, so quit and reopen Scribe after granting one. And a system-audio
tap that is *active* but never delivers a callback is the fingerprint of a
missing grant even when nothing was denied out loud — the Permissions pane
shows both counters so you can tell.

### Where Scribe lives once it is running

Scribe is a normal windowed app with a menu bar item. Closing the window does
not quit it: the menu bar item stays, and that is where you start and stop
recordings during a meeting without leaving the call window. Opening Scribe
again from the Dock or Spotlight brings the window back.

### The menu bar

The icon is the five bars of the logo. It says what Scribe is doing:

| Icon | Meaning |
|---|---|
| Five bars | Ready |
| Five bars and a dot | A meeting begins within ten minutes, or a call was noticed |
| A full capsule, bars that move, and the time | Recording. The bars follow the voices |
| The capsule with a line through it | Recording, without your voice |
| The capsule with an exclamation mark | One side is not heard |
| An empty capsule | Paused |
| A ring that runs out | The call has ended, and the recording will stop |
| A tick | Saved |
| An ear | Always Listening: the microphone is open |
| A triangle | Something is wrong. Open it to see what |
| **A coloured dot** | The AI has read a meeting, and you have not looked yet. The only colour there is |

**Press it** and a pane hangs from it, with one button, and under that at most one card: what is
wrong, a call that begins or ends, what came of the last meeting, what is still open with the
people of the next one, or what is due today. While it records, the wave shows you above the line
and the others below it, with the last words, **Mute**, **Pause** and **Mark**, and a line for a
note, which lands with the others in the meeting. **Ask** answers there, with three lines and the
sound of each.

| | |
|---|---|
| Option-click the icon | Starts, and stops and saves |
| Right-click it | A short menu |
| In the pane: Return, M, P, D, A | Record, mute, pause, mark, ask |
| ⌘. and Escape | Stop, and close |
| Scroll over "No limit" | Sets when it stops by itself |
| ⌥⌘M, from any app | Marks a moment |
| ⌃⌥⌘R, from any app | Starts and stops. Turn it on in Settings → Recording |

It can **open with your Mac**, quietly and without a window, so that no meeting is missed. It
asks once. Later the switch is in Settings → Finding Meetings, or in System Settings → General →
Login Items.

**Text size:** ⌘ and + makes the words larger, ⌘ and − smaller, ⌘ 0 puts them back.

**Newer versions:** Scribe asks once whether it may look on github.com for a newer version, once
a day. It tells you, and you download it yourself. Settings → Intelligence has the switch.

The main window has a floating glass sidebar: Today, Meetings, Promises, Ask, Live and
Settings. The button at its top makes it narrow, with only the icons. In
a small window it is narrow by itself, and the same button shows the names.
Settings also open in a window of their own with ⌘, and the two are the same thing: a
row of glass tabs named Intelligence, Audio, Recording, Always Listening, Finding Meetings,
Screen, Transcription, Vocabulary, AI Apps, Storage and Permissions. They are written
here as *Settings → Screen*.

---

## Setting up the iPhone and Apple Watch

The iPhone and Watch apps are installed from your Mac with a free Apple ID.
This is the part of Scribe that asks something of you every week, and it is
worth understanding why before you start.

A free Apple ID signs apps with a provisioning profile that **expires seven
days after it is issued**. When it lapses, the app does not warn you, degrade,
or ask for anything: tapping the icon shows "Unable to Verify App", and the
only way out is a rebuild from the Mac that has the signing identity on it.
This is Apple's rule for free accounts, not a limitation of Scribe. A paid
Developer Program membership would extend it to a year; Scribe stays free
instead, and automates the refresh.

### First install

Connect the iPhone by cable, unlock it, and run:

```
Scripts/ios-install.sh
```

One command, no arguments. You need Xcode, and to have signed in to it once with an Apple
ID, under Settings, Accounts. A free one will do. The script finds your team, gives the app
a name that belongs to you, resolves the right toolchain, removes any expired
profile for these bundles only, rebuilds with a fresh profile, installs over the
existing app, and launches it. The watch app is embedded in the phone app and is
signed by the same build, so one run covers both — but the watch needs to be
awake, unlocked and on the same network as your Mac for the transfer, and the
script tells you plainly if it could not reach it.

On the very first install from a new certificate, the phone needs the developer
trusted once by hand:

> Settings → General → VPN & Device Management → Developer App → Apple
> Development: *your Apple ID* → Trust

That is one time per certificate, not per install.

### One device at a time, and which version it has

```
Scripts/install.sh mac       # the newest release from GitHub, into Applications
Scripts/install.sh iphone    # the same as Scripts/ios-install.sh
Scripts/install.sh watch     # only the Watch, with what was last built for the iPhone
Scripts/install.sh check     # changes nothing, and says what each of them has
```

Each one ends by asking the device itself which version it has. While Scribe records on a
device, nothing is installed on it, because that would end the recording.

### Renewing it

Run `Scripts/ios-install.sh` again before the seven days are over, on any day after the one
it was installed on, and they start anew. Your recordings stay. Or let your Mac do it:

```
Scripts/ios-install.sh --install-weekly-job
```

This schedules it for Sundays and Wednesdays at 10:00 through `launchd`. Twice,
because a permission lasts exactly seven days, and once a week would leave nothing
for a day on which the phone is somewhere else. A run that was missed while the Mac
was asleep happens when it wakes. If you installed the job in 2026, run
the command again: the old one ran on Wednesdays only and could leave the app without
a permission.

Now and then Apple renews the Watch's permission without the shared group that its watch
face reads from. The script says so and carries on: the iPhone and Watch apps work, and the
watch face says "open Scribe" instead of showing whether Scribe is recording. To mend it,
open `iOS/Scribe-iOS.xcodeproj` in Xcode, choose the target **ScribeWatch**, then **Signing &
Capabilities**, tick the group under **App Groups**, and run the script again.

The job needs the phone reachable at that moment: cable, or Wi-Fi with "Connect
via network" enabled for it in Xcode's Devices window. If it fails it posts a
notification rather than failing quietly, and it posts a *separate* notification
when the phone was renewed but the watch could not be reached — because a watch
app whose profile lapsed while the phone's was renewed leaves the remote dead
and the phone fine, which is the confusing half of the failure.

Remove the job with:

```
launchctl bootout gui/$(id -u)/com.scribe.ios-resign && rm ~/Library/LaunchAgents/com.scribe.ios-resign.plist
```

### Permissions on the phone

The iPhone asks for the microphone the first time you record. Two further
grants are optional:

**Calendars**, if you turn on "Name recordings from my calendar". The request
comes from that switch and nowhere else, deliberately — a permission alert
between you and the record button is the one delay in this app that costs
something you cannot get back.

**Notifications**, if you use Watch Standby. Scribe uses them for the
still-on reminders and for a one-tap shortcut when a start from the wrist was
refused. Refusing removes those and nothing else.

There is no system-audio permission on iOS, because there is no iOS API that
could use one.

---

## Recording

### Starting and stopping

On the **Mac**, use the menu bar: see [The menu bar](#the-menu-bar). The main window has the same
buttons at the top.

On the **iPhone**, the **Listen** tab has one large button that starts, pauses and
resumes, with Stop beside it once something is running.

On the **Watch**, press **Listen**; see [Starting from your
wrist](#starting-from-your-wrist). When the Watch is used as a remote control for the
iPhone, its buttons change with the state: Record when idle; Pause and Stop while recording; Resume and Stop
while paused. While the phone is saving, no transport is shown at all rather
than a greyed-out one, because a disabled Stop beside the word "Saving" invites
you to keep pressing it.

You can also use Siri on the iPhone: "Start recording with Scribe", "Stop
recording with Scribe", and equivalents for Standby. Stopping needs nothing
more, because a running recording already holds the microphone. Starting brings
Scribe to the foreground first, which on a locked phone means unlocking it —
unless Watch Standby is already armed, in which case the recording begins with
the phone still in your pocket.

Siri sometimes hears "Scribe" as "Subscribe". If it does, make a Shortcut with
your own phrase — "start meeting" works well and does not have to mention
Scribe at all. The Listen tab has a button that opens Shortcuts for exactly
this.

### What gets captured

On the **Mac**, up to three files per recording:

- the **microphone**, mono
- the **system audio**, stereo, which is every remote participant summed
  together by the meeting app before Scribe sees it
- the **mix** of the two, stereo, which is what plays back

The two source tracks are kept in addition to the mix so either side can be
recovered on its own, and so a transcript can later be produced from the two
separately. See [Who said what](#who-said-what).

On the **iPhone**, one file: the microphone. That is not a setting and no
permission changes it. iOS gives an app its own audio and the microphone and
nothing else, so on a call the far end reaches Scribe through the earpiece or
speaker and back in through the microphone. Your voice will be clear; theirs
will sound like a room. Speakerphone helps a great deal; recording on the Mac
helps more.

Every recording writes down which of these it was *meant* to have, so an iPhone
recording opened on the Mac later reads as a deliberate choice rather than as a
Mac recording with two tracks missing.

A Mac recording can also carry text that was never spoken at all — see [Reading
the screen](#reading-the-screen-mac).

### Length, segments and disk

A recording on the Mac runs until you stop it. There is no length limit in the
app.

Audio is written in rolling segments and joined when you stop, which is what
makes an unbounded recording safe: an `.m4a` is only playable once its container
has been closed, so a process that dies mid-recording leaves the current segment
unreadable and every earlier one intact. **Save for good every** is five
minutes on the Mac and two minutes on the iPhone. The phone's failure mode is
not a crash but jetsam killing a backgrounded app, which gets no warning and no
chance to finalise anything, so its unfinalised tail has to be smaller.

Joining is lossless. The compressed AAC frames are copied into a new container
rather than re-encoded, so the joined file contains exactly the frames the
segments held.

Audio is AAC in an `.m4a` container at 48 kHz, 64 kbps per channel by default.
A microphone track is about 29 MB an hour. A measured 35-minute Mac meeting came
to 28 MB of mixed audio, 16 MB of microphone and 28 MB of system audio — about
72 MB for the three. Uncompressed 16-bit WAV would be roughly 345 MB an hour,
which is the difference between "unlimited length" being real and being a
slogan.

Below a threshold Scribe warns, and says in the menu bar how many hours of recording are left at
your current quality setting. Below a lower one it **pauses the recording rather than failing
mid-meeting**. The defaults
are 2 GB and 500 MB on the Mac, 1 GB and 250 MB on the iPhone.

### Pausing, timers and stopping by itself

Pausing stops writing but does not tear down the audio engine, the tap or the
aggregate device, so resuming is instant and glitch-free.

Scribe keeps two clocks and shows both: the **media clock**, which is the length
of the file, and the **wall clock**, which is how long you have been sitting
there. They diverge by exactly the time spent paused or interrupted. Everything
that has a position — transcript timestamps, markers, search results — is on the
media clock, so a recording that was paused for ten minutes still lines up with
its transcript.

**Stop by itself** is off at first on the Mac, where a machine on mains power can run
indefinitely, and set to two hours on the iPhone, where an unattended recorder
flattens the battery and fills the disk in a way that is not recoverable. Both
offer 15 minutes, 30 minutes, 1 hour, 2 hours, and Off or Never; the iPhone also
offers 4 hours. On the iPhone the picker is on the Listen screen rather than
buried in Settings, because it is a per-meeting decision.

The timer is a media-time budget. Pausing cancels it and resuming reschedules
it, so a paused recording does not lose that time from its allowance.

### Muting the microphone

Muting stops the microphone reaching the recording without touching the capture.
The system audio keeps recording throughout.

Nothing that happens to the microphone during a recording will stop that
recording. Not a mute, not an unplugged interface, not a route change, not a
grant revoked in System Settings while you are recording. On a Mac there is a
second source, and half a recording is worth more than the nothing you get by
ending it. Scribe retries a lost microphone in the background and shows
"Reconnecting…" while it does.

Every stretch with no microphone in it is written into the recording, with the
reason: *"No microphone for 1 stretch: 04:12–08:30 (Muted). System audio was
recorded throughout."* A transcript gap that says why is information; the same
gap with nothing attached is a bug report.

### Marking a moment

The interesting thirty seconds of a ninety-minute meeting are obvious while they
are happening and unfindable afterwards. A marker costs one keystroke at the
time.

On the **Mac**, press **⌥⌘M** from any app. It is registered with the window
server rather than as an app shortcut, so it works while you are looking at
Zoom, and it needs no Accessibility permission. If another app already owns the
combination, **Mark** in the menu bar does the same. The panel also shows how many marks this
recording has, and a flag travels along with the sound that was marked.

On the **iPhone**, the bookmark button appears beside the transport while
recording, with a haptic tap when a mark lands and a count in the corner.

Two marks within three seconds are treated as the same moment, because the
obvious failure of a one-key marker is pressing it twice. A later mark carrying
a note replaces a bare one at the same moment.

Markers are stored on the media clock, so they survive pauses. On the iPhone's
recording detail screen, tapping a marker plays from that point. Markers are
also given to Claude or ChatGPT when you ask them, with the transcript around each one, so
a summariser is told which parts you flagged at the time.

On the **Watch**, the Mark button does the same while it listens.

### Reading the screen (Mac)

Most of what an online meeting is about is never said out loud. It is on the
slide, in the shared document, in the code somebody is walking through, in the
chat panel nobody reads aloud. Scribe can watch one window while it records,
read the text on it with the recogniser built into macOS, and keep that text
beside the transcript with a timestamp — so a slide shown at 14:32 sits next to
what was being said at 14:32.

It keeps the text and nothing else. No screenshots are written and no video is
kept. An hour of screen recording is a few gigabytes; an hour of the text on
that screen measured between 109 and 493 KB, and unlike video it can be
searched and handed to a model. It is stored in the recording's `session.json`
rather than as a file of its own.

It is **off by default**, and it is a Mac feature. You turn it on under
Settings → Screen, and doing that is what asks macOS for permission to record
the screen.

**The quicker way to reach it.** There is also a button for it in the recording
controls themselves — in the bar at the top of the main window, and in the menu
bar panel, immediately next to Start. It is the same setting, in the place the
decision is actually made: the question "should this one be recorded with the
screen?" occurs to you as you start the meeting, not while you are in Settings
the day before. The button is tinted when screen reading is armed and outlined
when it is not.

It arms the *next* recording rather than changing the one in progress, because
Scribe reads the setting once when a recording starts. While a recording is
running the button therefore does only one thing: it stops a capture that is
already going. That direction is kept deliberately, because the moment you want
it is when something private appears on screen — and stopping the audio as well
would cost you the meeting. The recording carries on, and the text read up to
that point is kept and still saved with the recording.

**What it watches.** One application, never the desktop. By default that is
whichever app from your meetings list is on screen — the same list meeting
detection uses, matched the same way, so a call running in a Chrome helper
process is recognised as Chrome. You can also name a particular application
instead. Scribe takes that application's largest titled window that is on screen
and at least 400 × 300 points, because the shared content is in the big window
and the small ones are chat and controls. The choice is an application rather
than a window because a window identifier does not survive the app being
relaunched; the window is resolved fresh when the recording starts.

Nothing outside that window reaches Scribe. Notifications, a password manager,
unrelated tabs are not captured even while it is running. The pointer is
excluded as well, because a cursor is not text and it never stops moving.

**How often, and what it costs.** Scribe asks for a frame every two seconds by
default; 1, 5 and 10 seconds are also offered. Only *changed* frames are read,
and two things suppress the rest. macOS declines to send pixels at all for a
window that has not redrawn — measured at twenty of twenty-one frames over a
static window, at a mean CPU cost of zero — and Scribe fingerprints the frames
that do arrive and skips the ones whose layout has not moved. Over 90 per cent
of delivered frames were suppressed in both measured sessions. A slide left up
for four minutes is read once.

The cost is therefore per change rather than per second, and the interval you
pick barely moves it. A slide-sized window measured about **190 milliseconds a
pass, 1 to 2 per cent of one CPU core, and 109 to 128 KB of text an hour**. A
dense full-size editor window — a screenful of small text, which is the worst
realistic case — measured **1,463 milliseconds a pass, 9.8 per cent of a core,
and 493 KB an hour**. Where your own meetings land between those depends on how
much text is on the screen and on nothing you can adjust. Settings → Screen
reports what the current recording actually cost in the same terms, so this is
something you can check rather than take on trust.

**It never comes out of the recording.** Recognition runs on its own queue,
below the recording's, on a copy of the frame, with one pass in flight at a
time — a frame arriving while a pass is running is dropped rather than queued,
because the next frame is a better picture of the screen than a stale one would
be. Capture starts only after the recording is already running, and every way it
can fail ends in a message rather than a stopped recording. If the window closes
or the permission is withdrawn mid-meeting, the stream ends and the recording
carries on. When you press stop, the audio is finalised first and the screen
stream afterwards.

**Pausing stops it.** Pausing is how you say "not this part", and whatever you
do next is the reason. While paused, frames keep arriving and are discarded
without being fingerprinted, recognised or stored. Always Listening never reads
the screen at all: that mode starts recordings on its own from overheard speech,
and reading a screen because a conversation happened nearby is a much larger
thing to do unasked than recording the room.

**You can see it happening.** macOS lights its own indicator whenever anything
is capturing the screen. Scribe supplies the part that indicator cannot: the
transcript header names the window being read and counts what has been captured
so far. If capture was asked for and did not start, that line says why, because
a missing permission and an unopened meeting window have different answers.

**What you get.** Each stretch of text appears as a row in the transcript where
it happened, set apart from speech so it reads as a quotation of a screen rather
than as something somebody said; long ones collapse after six lines. The row
names the window it came from and, when the text stayed up for more than thirty
seconds, how long. Text that is still on screen the next time Scribe looks is
folded into the entry that is already there, keeping the moment it first
appeared, so a slide held for eleven minutes is one entry rather than three
hundred. Lines the recogniser was not confident about are dropped and counted
rather than dropped silently — a screenful of script macOS cannot read should
not look like a screen with nothing on it.

The rows appear as the recording runs, and they are still there afterwards: open
a meeting and choose **Transcript**, and its screen text is
back in place between the sentences it was shown under. Screen text also goes
into the Mac's search index and into the ChatGPT hand-off. It does not appear in
exported transcript files; see [Exporting](#exporting).

**Which languages can be read** is the sharpest limit here: English and Hindi in
Devanagari, yes; Urdu in Nastaliq, no. That is set out in full under [What Scribe
cannot do](#what-scribe-cannot-do). Where both scripts are on the same slide,
Scribe reads the screen twice — once with each promoted — and merges the two
readings by position, because macOS lets the first language you ask for dominate
to the point that asking for English first returns nothing at all for the
Devanagari beside it. Both passes always run, on changed frames only, and the
figures above are measured with both of them in.

### Recording a meeting automatically (Mac)

Scribe can notice when a conferencing app opens the microphone and offer to
record. This is **off by default**: an app that starts watching what other
applications do with the microphone should be doing it because you asked, not
because you installed it.

Under Settings → Finding Meetings you can choose to do nothing, to be asked, or to start
recording automatically, for each app by itself. Asking is the recommended one. After a few
recordings in the same app Scribe offers to do it by itself there. Before it records by itself
it counts down for five seconds, and **Not This One** stops it. In a browser it first waits for
twenty seconds, because a browser opening the microphone for anything at all looks like a meeting.

A meeting in your calendar that had a call and was not recorded is mentioned afterwards on Today,
once, so that you can do something about the next one.

The watched list starts with Zoom, Microsoft Teams, Google Chrome, Safari,
Webex, Slack, Discord and FaceTime, and is fully editable. Matching is on the
bundle identifier *and its children*, which is the detail that makes the feature
work at all: every modern conferencing app runs its audio in a helper process,
so Chrome's microphone use arrives as `com.google.Chrome.helper` and Teams
appears as several helpers at once. Matching on equality would have watched the
right list and never fired.

You will not be asked twice about the same call. Two stretches of microphone use
within two minutes count as one call, which is what stops a Zoom mute — which
drops and retakes the device — from looking like a new meeting each time. You
can also tell Scribe not to ask again for a particular app for the rest of the
session.

### Stopping when the meeting ends (Mac)

The problem this solves is forgetting. A call finishes, everyone leaves, you
move on to the next thing, and Scribe is still recording an empty room — which
you discover an hour later, or the next morning.

So when the conferencing app leaves the call, Scribe tells you and then stops on
its own. There are two periods, and they answer different questions.

**The waiting period** is how sure Scribe has to be that the call is over. Two
minutes by default, of the app being completely off the microphone. This is what
makes a mute, a reconnect or a swapped headset safe: all three look exactly like
the call ending for a few seconds, and none of them survive two minutes.

**The countdown** is how long you get to disagree. A minute by default, and it
is not a second safety margin — by the time it starts, the call being over is
settled. It appears in three places at once, because when a call ends you are
looking at Teams or Chrome and not at Scribe:

- In the **menu bar**, where the running time is replaced by `Stopping 0:47`.
  This is the one that is always on screen.
- In a **notification**, with **Keep recording** and **Stop and save** on it.
- On the **banner** in Scribe's window.

Press **Keep Recording** anywhere and the recording carries on, and Scribe will
not raise it again for that recording. Do nothing and it stops and saves, which
is the outcome that stops an empty room being recorded all afternoon. If the
call comes back during either period — a reconnect, or everyone returning — the
countdown is cancelled by itself and nothing is stopped.

Settings → Finding Meetings offers four policies: never stop, tell you but keep
recording, tell you and then stop (the default), or stop immediately with no
warning. Both periods are adjustable.

**Which recordings this applies to.** Any recording where one of the watched
apps was genuinely using the microphone, whether Scribe started it or you
pressed Record yourself — including the common case of starting Scribe first and
joining the call afterwards, which Scribe notices and adopts while recording.

A recording with no conferencing app in it is never stopped automatically. There
is nothing to conclude an ending from, so nothing is concluded: a voice memo or
an in-person meeting runs until you stop it.

A calendar event's end time never stops a recording either. Meetings run over,
and the part people stayed late for is usually the part worth keeping. While the
scheduled slot is still running, Scribe waits twice as long before concluding
anything.

### Always Listening (Mac)

Always Listening keeps the microphone open all day and turns whatever is said
into ordinary recordings. It is a Mac feature; iOS gives an app no way to do it.

It is not one endless recording. There are two states that alternate:

**Listening.** A speech gate holds the microphone open and measures the room.
Nothing is written and no session exists. On a normal day nearly all the time
goes here, and it costs no disk at all.

**Capturing.** Somebody started talking, so Scribe records an ordinary session —
seeded with the two seconds the gate had already buffered, so the first word is
not clipped. When the room has been quiet for 25 seconds the recording stops,
the session is saved, and the mode goes back to listening.

Each conversation is a normal recording: playable, transcribable, searchable,
and available to the ChatGPT hand-off through exactly the same paths.

It takes 0.3 seconds of continuous speech to open a conversation, which is about
a syllable — long enough that a door or a cough does not start a recording,
short enough that a single word does. Conversations shorter than 4 seconds, or
containing less than 1.5 seconds of speech, are discarded rather than saved.
Speech from the machine's own audio can *keep* a conversation open but never
*starts* one, so arming the mode and watching a film does not record the film.

The mode records your microphone **and your computer's audio**, and the menu bar
panel says so before you turn it on, and while it is on. For as long as the microphone is open the
menu bar icon is an ear, and while it keeps a conversation the ear is in a full capsule. They are
different shapes rather than different colours, because a menu bar has none.

Because the mode is armed until you turn it off, and because quitting the app is
not turning it off, the setting persists across launches and is restored loudly
rather than quietly on the next one.

Recordings this mode makes are deleted after **10 days** by default. That rule
applies *only* to recordings tagged as Always Listening — never to a recording
you started yourself, and never to anything recorded before the tag existed. Ten
days was chosen against a measured cost: capturing the machine's audio as well
as the microphone put the rate up from 33 MB to 46 MB per hour of conversation,
so the window came down proportionally to keep the footprint where it was
originally sized — roughly 1.9 GB for somebody who talks four hours a day.

The mode will not open a conversation when free space is below 5 GB.
Deliberately far above the recording disk guard: a recorder that runs on its own
should give up much earlier than one you are sitting in front of.

### Starting from your wrist

**The Watch records by itself.** Open Scribe on it and press **Listen**, or put the
Listen button on your watch face and touch that. You feel one tap when it is really
hearing something. The screen goes dark when you lower your wrist and it carries on.

- **How long.** Under the button, choose until you stop it, 15 or 30 minutes, 1, 1½ or
  2 hours. If the screen is on a minute before the end, your wrist is tapped, and one
  touch adds 15 minutes.
- **While it listens** there are three buttons: Mark, Stop and Pause. Pinching finger
  and thumb together twice also starts and stops it.
- **Without looking.** Say "Listen with Scribe", or set the Action button of an Apple
  Watch Ultra to Scribe's Listen control.
- **It starts only from an open app.** watchOS lets a recording continue in the
  background and does not let one begin there. That is why the buttons open Scribe.

**If a call or Siri takes the microphone**, Scribe has to stop hearing, and watchOS does
not let it start again by itself while your wrist is down. You get a notification. Tap
it, or open Scribe, and it goes on in the same recording, with the gap marked. The screen
never says "Listening" while nothing is heard.

Sound is saved in two-minute pieces and sent to your iPhone as it goes. If the battery
runs out, everything up to that moment is kept. Nothing is deleted from the Watch until
your iPhone has confirmed that it has the same piece.

**Using the iPhone's microphone instead.** Swipe down in the Watch app for a remote
control of your iPhone. iOS does not let an app that is closed switch the microphone on,
so this needs **Watch Standby**, in the iPhone app under Settings. Standby holds the
microphone open, uses battery and keeps the orange dot lit. Most people will not need it.

### When a recording is interrupted

Three different things can interrupt a recording, and Scribe treats them
differently.

**The process dies.** A crash, a power cut, a force quit. The segments written
so far are intact and the last one, which was open at the time, is not. On the
next launch Scribe finds the orphaned segments and offers to reassemble them,
naming each recording and estimating how much audio is there before you commit.
Segments are deleted only once a join has succeeded, and **Not Now** touches
nothing and asks again next launch.

Reassembly can also come back with nothing. When it does, a second banner names
each recording it could not rescue, says what was attempted — how many segments,
from which sources — and which of two things went wrong. Either the segments
listed audio that turned out to be missing when Scribe went to copy it, or they
were still being written and never received the index that says where the audio
inside them begins and ends. The second is the genuinely unrecoverable one: the
sound is in the file and nothing is left that tells macOS how to decode it.

That verdict is written into the recording's own folder, so the offer does not
come back on the next launch, and three choices go with it. **Reveal in Finder**
puts you in front of the files. **Try Again** forgets the verdict and puts the
recording back in the offer, which is worth doing after a macOS update. And
**Discard** moves the folder to the Trash rather than deleting it, with the
confirmation naming how much is going. That is the one asymmetry worth knowing:
deleting an ordinary recording is final, but *unrecoverable* is Scribe's opinion
rather than a fact about the bytes, so this one stays reversible until you empty
the Trash. The banner stays on screen until you take one of those three; it
stops asking, but it does not fade away.

Quitting with ⌘Q during a recording is handled properly — Scribe waits for the
audio to be flushed and joined before the process exits.

**The system takes the microphone away (iPhone).** A phone call, Siri, another
app taking the input. Audio stops arriving whether or not Scribe agrees, so the
file is shorter than the wall clock and has a hole in it. Scribe records where
the hole is and why, shows it in the recordings list as well as on the detail
screen, and — where the system did not bless an automatic resume — leaves the
recording paused and says "Interrupted" rather than showing something that looks
live.

**The microphone alone goes away.** Covered above under [Muting the
microphone](#muting-the-microphone): the recording continues, the gap is
recorded with its reason, and Scribe keeps trying to get the microphone back.

---

## Transcription

**Whisper writes every line**, in English, Urdu and Hindi. It runs on your Mac, from a
model you download once, and it hears far better than anything else here.

While you record you first see a quick preview from Apple's recogniser. Whisper follows a
sentence or two behind. It waits for a pause, so that it hears whole sentences, and puts
its words where the preview was. When you stop, only the last few seconds are left to do.

A saved recording is read by Whisper from beginning to end. It is cut where people pause
and where they change language, because a recogniser that is told the wrong language
translates instead of writing down what was said. Urdu is written in Nastaliq and Hindi in
Devanagari.

On test meetings in which every word is known, in English, Urdu and Hindi mixed, 9 to 10
words in 100 come out different from what was said. It was 13 before. On clear English it is
4. No recogniser is perfect, least of all with several people in a noisy room, so names and
numbers are worth a look. [Vocabulary](#custom-vocabulary) teaches it the names you use.

### How the language switching works

This is about the preview, and about the second choice under [Choosing an
engine](#choosing-an-engine). The language decision comes from the audio, not from the text.

A small whisper model — about 78 MB — runs language identification over a
1.5-second rolling window every 0.15 seconds, at about 33 ms a window. Those
votes are what move the committed language. **Measured switch latency is 1.29
seconds at the median.**

Two conditions have to be met before a switch commits, and they guard against
different things. Two consecutive agreeing windows reject the isolated wrong
window. And 1.05 seconds of *voiced* audio must be attributable to the new
language, which is what rejects a stray foreign word — successive windows
overlap, so a vote count alone can be satisfied inside a single word, but a
second of speech cannot. Silence is excluded rather than discounted.

Each finalised Apple result is then tagged from the windows covering its own
time range, and Apple's per-token confidence is folded in as confirmation. When
the two agree, certainty goes up. When they disagree, the acoustic call stands —
it is the better measured of the two — but certainty goes down and the segment
is flagged, so a disagreement between two independent detectors is visible
rather than hidden.

If the decision is Hindustani, that utterance's audio is pulled back out of a
short history buffer and sent to the large whisper model, and the text is
replaced in place with native script when it returns — roughly a second later,
arriving as a retroactive correction to text you could already read. The
romanized version is kept alongside, so the correction is inspectable rather
than a silent overwrite.

If no language-ID model is installed, switching falls back to Apple's confidence
signal alone and the status line says so. That signal only arrives on final
results, roughly every three seconds, which puts a floor of about 2.8 seconds
under detection.

**Urdu versus Hindi is decided lexically, not acoustically**, because they are
largely the same spoken language. A small lexicon of marker words scores each
utterance; when the evidence is genuinely balanced, Scribe falls back to your
**Script for ambiguous speech** setting, which defaults to Urdu, and flags the
segment as ambiguous. Whisper's own confidence was tested as a discriminator and
rejected: it preferred Hindi on every clip, including genuinely Urdu ones.

You can also pin the language by hand when you know a meeting is entirely in one
of them. Pinning stops the router revising it.

### Choosing an engine

Under Settings → Transcription:

| | What you get |
|---|---|
| **Whisper** (standard on the Mac) | Whisper writes every line. You see a quick preview first. |
| **Apple for English, Whisper for the rest** (standard on the iPhone) | Quicker and lighter. English is Apple's, Urdu and Hindi are Whisper's. |
| **Apple only** | Fastest, but Urdu and Hindi come back in Latin letters. |

**Listen to** decides which side is written down, and it is **both sides** at
first. This is worth explaining because the single-source
options look tidier and are a trap: a meeting has two sides, and either
single-source choice silently discards one of them. A real 7:25 stand-up
recorded with the system-audio source selected produced a transcript containing
not one word the user themselves had said, with nothing in the interface
indicating that half the meeting was missing rather than silent. The mix is also
the track you play back, so its timestamps line up with the audio you are
listening to.

The cost of the mix is real and worth stating: overlapped speech transcribes
worse than clean speech, so some phrases come back poorer than they would from
an isolated track. That is a quality trade on some utterances against
structurally losing half the content. Both single-source options remain
available if you want one side only.

### Models you need to download

**Today** offers the first of these when it is missing. All of them are under Settings →
Transcription → Speech models.

| Model | Size | Notes |
|---|---|---|
| **Large v3 Turbo (light quantisation)** | 874 MB | Recommended on a Mac. The accuracy figures here were measured with it. |
| Large v3 Turbo (quantised) | 574 MB | Nearly as good. Recommended on an iPhone, or when space is short. |
| Small (quantised) | 190 MB | Noticeably worse on Urdu. |

**To listen twice** four more models are needed, 719 MB together: a second
recogniser for Urdu and Hindi, a model that tells voices apart, one that removes echo,
and the small language detector. Download them on Today or under Settings → Intelligence.

**To hear two languages at once** there is one more, 1.66 GB: Tara, a Whisper large-v3 model
trained by Trelis on people who mix Hindi and English in one sentence, which for the ear is the
same as Urdu and English. It is used in the second listening, for the lines in which Urdu or Hindi
was heard.

Every file is checked against a checksum when it arrives. Downloads are resumable, and a
file is only treated as installed when it is present *and* the right size — a half-written
model fails to load later with a message that names neither the file nor the reason.

With the engine *Apple for English, Whisper for the rest*, the language-detection model
(about 78 MB) is fetched automatically when a transcription model is already installed,
which continues a decision you have already made rather than making a new one.

Everything runs offline once a model is on disk.

One first-run cost is Apple's rather than Scribe's, and it is large. If you have
never used dictation, installing Apple's multilingual speech assets took **815
seconds — about fourteen minutes — and roughly 1.8 GB** when measured, and the
download was not resumable in any way that could be observed. It is not a
single-locale download: it brought the installed locale count from 9 to 38.

### Names and words it should know

Names, products and in-house jargon the recogniser keeps getting wrong. Mac:
Settings → Vocabulary. iPhone: Settings → Words → Names and words it should know.

Terms are kept strictly separate by language, and this is the whole design
rather than tidiness. Whisper's prompt does not merely suggest vocabulary — it
conditions the decoder's *orthography*. Earlier in this project, feeding
Latin-script context into an Urdu decode made the model return romanized Latin
instead of Nastaliq: the feature meant to improve recognition destroyed the
output it was improving.

So a term is validated against its language's script when you type it, filtered
again by script before it reaches a decode, and refused with an explanation if
it is in the wrong one. Terms are capped at 48 characters — a whole sentence in
the prompt is context, not vocabulary — and at most 24 terms per language reach
any one decode.

Urdu and Hindi keep separate lists. Unresolved Hindustani draws on the Urdu
list, since they share a script.

### Transcribing a saved recording again

Any recording can be transcribed, or transcribed again, from its row on the Mac
or its detail screen on the iPhone.

On the iPhone this runs as a foreground pass rather than during the recording,
which is a platform limit rather than a preference: iOS refuses Metal to a
backgrounded app, so a live whisper pass could not survive the screen locking —
which is the normal state of a phone on a table during a meeting. Keep Scribe
open and the screen on until it finishes.

Re-transcribing replaces the saved transcript. Where that would discard
something you cannot reproduce, Scribe confirms first and archives the old
transcript beside the recording as a JSON file rather than deleting it. If the
archive cannot be written, the pass does not run — replacing a transcript with
no way back is the outcome the confirmation exists to prevent, and doing it
anyway because the backup failed would be worse than not transcribing.

Only one transcription pass runs at a time, and none can run while a recording
is in progress. Both engines hold a speech-locale reservation, and reservations
are a capped global resource on the machine.

### Who said what

**The second listening** is what makes a transcript good. It starts by itself after every meeting
once its models are there, and it is also in a meeting's **More** menu. It listens again to the
separate tracks with several recognisers, removes the call from your microphone and tells people
apart by voice. Where the recognisers heard different words, the one that most of them heard is
taken. A line that only one of them heard at all is not written down, because that is how words
come into a transcript that nobody said. Lines they could not agree about are marked *Unclear*.
It takes about a quarter of the length of the meeting on an M5, stops at once if you start
recording, waits while the battery is under half, and keeps the transcript it replaces beside the
recording: **More → Put Back the Earlier Transcript**. Right-click a line to say who a speaker is.

**Your older meetings** can have it too. Today offers it once, and they are then done at night,
one after the other, while the Mac is charging. Meetings whose sound is only in iCloud are asked
about separately, because it has to be fetched first.

Everything below describes a transcript that has not been listened to twice. It has no
voice separation. What it has is two capture paths, and on a call those paths divide the participants into "the
person holding this Mac" and "everyone else". That is a real and useful split —
it is the difference between a commitment you made and one you merely heard —
but it is not speaker identification. Three people on the far end are one
*Others*.

Three things have to line up before a transcript can be split at all:

1. The recording captured system audio. A phone never does. A Mac only does when
   the grant was given and the setting left on.
2. Something could tell the sides apart. While you record, Scribe writes down both together
   and looks at which side was sounding, so the live text already says **You** and **Others**.
   Where both speak at once, it says neither. The careful listening afterwards hears each side
   by itself, and tells the others apart by their voices. **More**, then **Write Down Each Side
   Separately**, does the first half of that by hand.
3. Both sides actually said something.

So the common case is *not* a clean split, and Scribe says which case a given
recording is in — split, one side only (and which), mixed, or a single
microphone that heard the whole room — in the transcript header, in a badge on
the Mac's recording row, and in the briefing sent to Claude or ChatGPT. A
transcript that labels every line "You" when only the far side was transcribed
is an actively misleading thing to hand to a summariser.

**Speaker labels need headphones.** This is the part most likely to catch you
out. The first real two-sided transcript this feature produced — a 7:21 stand-up
recorded through the Mac's speakers — came back with both sides saying nearly
the same words, because the microphone was hearing the far end through the
speakers. The same utterance was transcribed twice and labelled once as each
person. That is worse than no attribution: a summariser handed a transcript
where every commitment appears under both labels does not produce a slightly
noisier answer, it produces a confidently wrong one about who owns what.

Scribe measures this rather than assuming it. It compares the content words each
side used within the same ten-second window; a clean two-sided exchange scores
well under 0.2 and the speaker-bleed stand-up scored around 0.5, so anything at
or above 0.35 is reported as suspected crosstalk. When it is suspected, the
transcript says the labels are not trustworthy and why, and Claude or ChatGPT is
told to distrust them rather than hiding them.

If your Mac library contains recordings that were transcribed from one side
only, Settings → Intelligence → Older meetings offers to repair them in bulk. It re-transcribes
each from its mixed track — which contains both sides — keeps every existing
transcript as a file beside its recording, and can be stopped at any point with
whatever has finished staying done. It estimates the time from the actual audio
rather than a per-recording rule of thumb; a single mix pass over the 7:21
stand-up measured 425 seconds, or 0.96× realtime.

---

## Working with recordings

### Where recordings live

One folder per recording, under `~/Documents/Scribe` on the Mac and inside
Scribe's Documents folder on the iPhone, where the Files app and a USB
connection can both reach it. Each folder holds a `session.json` and the audio
files it names. The layout is identical on both platforms, so a session folder
copied off a phone opens on the Mac.

On the Mac, a meeting's **More** menu has **Show in Finder**, which reveals it in the
Finder.

**Keeping them somewhere else (Mac).** Meetings accumulate, and an internal SSD
eventually notices. Settings → Storage lets you put the folder anywhere you
like, including an external disk: choose a folder, and Scribe makes a `Scribe`
folder inside it and writes new recordings there. The pane also tells you how
much room is left on that volume and how much the recordings already there are
using.

Recordings you have already made stay where they are, and Scribe offers to move
them across when you pick the new folder. Moving never overwrites and never
deletes anything before the copy has landed, so an interrupted move leaves every
recording readable in one place or the other — never in neither. If a recording
of the same name is already at the destination, it is left alone rather than
replaced, and reported as skipped.

The one thing worth knowing about an external disk is what happens when it is
not plugged in. Scribe does **not** refuse to record. It saves to your Documents
folder instead and says so, in Settings → Storage, naming the folder it could
not reach. A recording with nowhere to go is a meeting lost, which is far worse
than a meeting saved in the second-best place. Reconnect the disk and the next
recording goes back to it; nothing is deleted in the meantime.

The folder cannot be changed while a recording is running, for the same reason:
segments are being written into it at that moment.

### Finding something

On the Mac, use **Ask**. On the iPhone, use the search field in **Meetings**. Both look
through everything that was said and anything read off a screen, and never open the
recordings themselves, which may be in iCloud.

Words are matched as you typed them first, and then by how they sound, so that a word is
found whichever letters it was written down in.

### Reading a recording back

Choose a meeting in **Meetings**, then **Transcript**. Lines by one person run together
under their name. Click any line to hear it. The menu at the top shows it as it was
spoken, in Roman letters, or in English, which is made on your Mac. Lines that were not
clear have dots under them, and right-clicking one lets you correct it.

**Live** shows the recording that is being made now.

### Playing back, renaming, deleting

On the **Mac**, press **Play** in a meeting, or any line of its transcript. On the **iPhone**, playback
is in the app: swipe a row to play, or use the detail screen, where tapping down
a list of markers seeks rather than reloading.

Rename from the **More** menu on the Mac, and by
swiping a row on the iPhone. A name you type is never overwritten by automatic
naming.

A recording is named after the clock at first — *"Recording Sep 9, 03:25"* — or after a
calendar event if you turn that on. When your Mac has read a meeting that still has the
clock's name, it is called after what it was about: *"Moving the launch to Tuesday"*. Every word
of such a name has to be in what was found, or it is not used. A name from you or from the
calendar is never changed. Scribe skips all-day
events, ones you have declined and ones with no other guests, because those are
not meetings, and if nothing fits it keeps the date and time rather than
guessing.

Deletion removes the folder and everything in it and cannot be undone, so it is
always confirmed. The iPhone supports multi-select; when four or fewer
recordings are selected the confirmation names them, because seeing the name of
a real meeting among the test recordings is what stops the tap, and a dialog
listing forty titles is scrolled past rather than read.

### Exporting

On the Mac, open a meeting, choose **Share**, then **Export** beside *Save as a file*.

**Transcript**, in Plain Text, Markdown, JSON, SubRip (`.srt`) or WebVTT
(`.vtt`), to a file you name. The Markdown renderer places Unicode bidirectional
isolates around the timestamp and the speech, so a line of Urdu containing an
English word does not reorder itself on screen. These five are a record of what
was *said*: text read off the screen is not in them.

**Audio**, either the mix as one file or the microphone and system-audio tracks
as separate files. Audio is *copied*, never re-encoded: the segments were
already joined into an `.m4a` of AAC frames when the recording stopped, so the
export is byte-identical and a SHA-256 of both source and copy is compared to
prove it. A copy that does not match is discarded rather than shipped.

**Everything**, which writes a self-contained folder: the audio, the transcript
in every format, the full session metadata — including any screen text, with its
timestamps — and a `manifest.json` listing each file with its size and hash.
Exports default to `~/Documents/Scribe/Exports`, so nothing leaves Scribe's own
folder unless you choose somewhere else.

The export code touches only Foundation and CryptoKit, so there is no path
through it that could reach the network even by accident — and a verification
script checks the built binary for networking symbols rather than trusting that
claim.

On the iPhone, the detail screen has a Share button that shares the audio file
itself, out of the session folder, rather than a copy made somewhere else.

### Asking Claude or ChatGPT

On the Mac, open a meeting and choose **Share**. There are two ways.

**One meeting, once.** Ask Claude or Ask ChatGPT opens that app with the words of the
meeting already written, and you press send. **What Was Missed?** also sends Scribe's own
list and asks what is missing or wrong. Copy the whole answer, choose **Bring an answer
back**, and Scribe takes in only what was really said.

**Whenever you ask.** In Settings, Intelligence, connect Claude or ChatGPT. Then turn on
**Connected AI apps** for the meetings you want them to be able to read. They see those
meetings and no others, never the sound, and can change nothing. They can suggest
something Scribe missed, and you decide.

Each company is agreed to separately, and both can be switched off.

From **Share**, on the Mac and at the top of a meeting on the iPhone, choose Claude or ChatGPT and pick one of the built-in prompts — Meeting Notes, Key Takeaways,
Action Items, or a combined summary — or write your own and keep it for next
time.

**Everything, Including the Screen.** A fifth prompt appears on any recording
that read the screen, for any length of time, and only on those. It asks for a
summary, the key takeaways and an action-items table, then for what was actually
on screen — and then for the part that makes it worth having, which is the two
read against each other. Specifically: the figures and dates that speech left as
"this number" or "the second option", resolved from whatever was displayed at
that timestamp; what was shown but never discussed, which is often the most
useful thing in the reply; what was discussed but never shown, so you know which
claims nothing backs; and anywhere the screen and the speech disagree, reported
as a disagreement rather than quietly resolved.

It is strict about two things that a model otherwise gets wrong here. Screen
text was displayed, not spoken, so it is never attributed to a speaker. And
because the text was read by optical character recognition, it can be partial or
garbled — the prompt asks for that to be said plainly rather than smoothed into
a confident figure nobody actually wrote.

**Scribe never talks to OpenAI.** It has no API key and makes no network
requests of its own. It opens your own signed-in ChatGPT client with the message
already written: the desktop app through its URL scheme, or chatgpt.com in your
browser, or the iOS share sheet. **You press send.** The audio is never sent,
only the text.

The first hand-off shows a confirmation explaining exactly that, and nothing is
sent until you have read it. You can turn the whole feature off, which removes
the button — a user who wants the app to stay local is entitled to remove the
button rather than to be trusted not to press it.

Along with the transcript, Scribe sends a short briefing: when the meeting was,
how long, which languages are in it, what the speaker labels do and do not mean,
what was on the screen, and which moments you marked. The language part is not
politeness. A model
handed Nastaliq with no explanation treats it as corruption — it apologises for
the "encoding problem", or silently summarises only the English and presents
that as the whole meeting. Neither is recoverable by you, because you cannot
tell from the answer that half the meeting was dropped.

If the recording read the screen, that text goes too, in its own block after the
transcript rather than woven through it — so the transcript you export and the
transcript the model reads stay the same document. The briefing explains what
the block is: that nobody spoke those words, that they were written on a screen,
that both sides carry the same clock so a slide can be matched to the speech it
was shown under, and that machine-read text contains recognition errors and
should be flagged rather than repeated as fact. Without that, a model attributes
whatever was on the slide to whoever happened to be talking.

**Nothing is ever shortened.** The transcript and the screen text are measured
and carried as one thing, so neither can be quietly left behind to make the
other fit. Short ones go straight into the message box. Longer ones travel
beside the link instead of inside it: on the clipboard
with the prompt telling you where to paste, or as a `.txt` attachment on iOS,
which the share sheet handles natively. The thresholds are measured, not
guessed. The desktop app accepted a 2,224,945-character URL intact, so the
200,000-character inline limit is set for responsiveness rather than because
anything breaks. The browser is bounded by a 64 KiB request head at the edge: a
65,323-character URL was answered and a 65,403-character one was dropped at the
transport with no response at all, so the inline limit is half the measured
ceiling, leaving room for the session cookies of a signed-in user.

Urdu reaches those limits about six times sooner than English, because each
Nastaliq letter is two UTF-8 bytes and becomes six characters once
percent-encoded.

On the iPhone you can turn on an automatic hand-off, which composes and opens
the share sheet by itself when a recording finishes. It is off by default,
because putting a transcript in front of OpenAI without being asked each time is
exactly the thing to opt into rather than discover. It waits for the
post-recording transcription pass to finish, and if that lands while the phone
is in your pocket the hand-off is queued and offered at the next launch rather
than dropped — iOS will not let a backgrounded app put a sheet up.

### Bringing a Mac recording onto your iPhone

If your Mac's Documents folder is in iCloud Drive, the phone can already *see*
your recordings in Files — but Files can only play the audio. Importing brings a
recording into Scribe with its transcript, its speaker labels, its markers, any
text it read off the screen, and its hand-off.

Tap **Import** in the Meetings tab, or the button on the empty state, and
pick the recording's folder in iCloud Drive → Documents → Scribe. You can pick
either the folder or the `session.json` inside it; both name the same recording.

Scribe reads the metadata first — a few hundred kilobytes — and shows you what
the import would do before fetching a single audio byte: the title, the length,
how many transcript lines, how many megabytes, and whether it is already on the
phone. Cancelling at that point costs nothing, which matters on cellular data.

Only the **mixed** track is copied when there is one. A 35-minute meeting is 28
MB of mix against 72 MB for all three tracks, and the other two buy the phone
nothing it can use: playback wants the mix, and the transcript is already in the
metadata. What is left behind is named rather than dropped silently, both during
the import and afterwards on the detail screen. When there is no mix — an
iPhone-recorded session, or a Mac one captured with system audio off —
everything present is copied, because dropping one of two tracks that are not a
mix of each other would lose actual conversation.

The source folder is **read and never written**. Everything lands in a staging
directory inside Scribe's own container and is moved into place in one step at
the end, so a download that fails, stalls or is cancelled leaves your library
exactly as it was and the Mac's copy untouched. Every failure message says so
explicitly, because the thing you fear when a transfer of your only recording
fails halfway is ending up with two broken copies.

An imported recording is marked as imported in the list and on its detail
screen. Transcribing it again on the phone is confirmed first: the Mac produced
those speaker labels from separate microphone and system-audio tracks that
stayed on the Mac, so re-running whisper here would replace two labelled sides
with one unattributable mix.

This is for recordings made on the Mac. The other direction needs nothing from you: once
the two are paired, what the iPhone hears goes to the Mac over your Wi-Fi, and what the
Mac finds comes back.

---

## Settings worth understanding

Most settings do what their labels say. These involve a real trade-off.

**Finding Meetings → When the meeting app leaves the call.** Tell you and then stop, by
default. The alternative people reach for is "tell me but keep recording", and
it is worth knowing why that is not the default: a prompt nobody is there to
answer is indistinguishable from no prompt at all, and the recording runs on for
the rest of the day. What you are trading is the small chance of a recording
ending a minute after a call you were still in — recoverable by pressing Keep
Recording, or by starting another — against the certainty of empty rooms being
recorded whenever you forget. The countdown is the thing that makes the trade
safe, so shortening it below thirty seconds is not advisable.

**Storage → Folder (Mac).** Your Documents folder by default, and worth moving
only when you have somewhere better — an external disk, most likely, once a few
hundred meetings have accumulated. The trade-off is not space against speed; it
is space against the disk being there. An external volume can be unplugged, and
Scribe's answer to that is to save to Documents and tell you, rather than to
refuse to record. That means a folder you chose is a preference and not a
guarantee, and after an unplugged session your recordings are in two places
until you move them. The pane always names the folder actually in use.

**Screen → Read the text on screen while recording.** Off, and off for a reason
beyond caution: switching it on is what asks macOS for permission to record the
screen, which is the broadest grant in this guide. What Scribe does with it is
narrow — one application, named on screen while it runs, no images kept — but
that is a judgement to make at the moment you are asked rather than to inherit
from a default. What you get for it is the half of a meeting nobody says aloud;
what it costs is 1 to 10 per cent of one CPU core and 100 to 500 KB an hour,
depending entirely on how much text is on the screen. The interval picker is the
smaller decision it looks like, because text is only recognised when the screen
changes.

**Watch Standby → Turn off after.** Standby holds the microphone open, so this
number decides how long the battery drains and the orange indicator stays lit
after you have forgotten about it. An hour covers the meeting you armed it for
and bounds the mistake. Twelve hours is the ceiling for a *number*; past that,
what you want is **Never**, which is a different commitment and says so — it is
confirmed rather than picked, and only you can end it.

**Always Listening → Days to keep.** Ten days by default. Longer means the
conversation is still there when somebody remembers it happened last month;
shorter means a smaller footprint. Zero keeps everything indefinitely, which on
a mode that records all day is a decision rather than a default. The rule only
ever touches recordings this mode made.

**Transcription → Listen to.** Both sides by default, for the reasons under
[Choosing an engine](#choosing-an-engine). Choosing a single source is choosing
to transcribe one side of your meetings.

**Appearance (iPhone).** System by default, because the OS-wide setting is
already an answer and one that changes at sunset on its own. Light and Dark
override it for Scribe only. The Mac has no such setting: its appearance is a
system-wide preference with its own control in System Settings, and duplicating
it here would be a second switch for the same fact.

Two more are worth a sentence each. **Quality**, on the Mac, trades size for
fidelity: small files, standard or best are 32, 64 and 128 kbps for each side. Standard is the
basis of every size figure in this guide. **Save for good every** trades files-per-meeting
against how much a crash costs — at most the last segment, always.

---

## Privacy, and where your data lives

Recording, transcription, screen text recognition, search, indexing, export and
storage happen entirely on your device. Scribe has no server, no account system,
no analytics and no telemetry.

Reading the screen deserves saying plainly rather than leaving to inference,
because it is the most serious permission Scribe ever asks for. It stays local
like everything else: frames of one window are recognised inside Scribe's own
process by the text recogniser built into macOS, and then discarded. No
screenshot is written to disk, no image is kept in the recording, and nothing is
uploaded. What survives is text, in the same `session.json` as the rest of the
recording, on the same volume as your audio. It is off unless you turn it on, it
is scoped to one application, macOS lights its indicator for as long as it runs,
and Scribe names the window on screen while it reads it.

Your recordings are in `~/Documents/Scribe` on the Mac — visible in the Finder,
covered by your normal backups, needing no special entitlement — and in Scribe's
Documents folder on the iPhone, exposed to the Files app and to USB.

If those recordings appear in iCloud, it is because *your Documents folder* is
in iCloud Drive, which is a setting you made in macOS. Scribe does not put them
there and has no iCloud container of its own. One consequence worth knowing: in
that arrangement audio files can be evicted to iCloud and left as placeholders
on disk until something asks for them. That is why search reads an index instead
of the recordings, and why importing one onto the phone is a real download with
a progress bar.

The search index — transcripts and screen text — lives in Application Support
rather than beside your recordings, deliberately, so a cache file rewritten on
every pass is not syncing.

**What can leave your Mac, and when.** This is the whole list.

| What | Where it goes | When |
|---|---|---|
| The words of one meeting | Claude or ChatGPT, through your own account | When you choose it for that meeting and press send there |
| The words of meetings you have shared | Claude or ChatGPT | When you have connected that app, shared the meeting, and ask it something |
| Recordings and their results | Between your own Mac and iPhone, over your Wi-Fi, encrypted | After you have paired them |
| A reminder you asked for | Apple's Reminders, which may sync with your iCloud | When you press Add Reminder |
| A request for a speech model | Hugging Face, GitHub, or Apple | When you ask for one |
| A question whether there is a newer Scribe, with nothing about you in it | GitHub | Once a day, if you said yes |

Reading your meetings happens in Ollama on this Mac, at an address that only this Mac can
reach. The sound is never sent to any company. Scribe has no way to send a message or to
delete anything of yours by itself, so there is no setting for either.

To stop all of it: do not connect the apps, turn off **Offer Claude and ChatGPT** in Settings, AI Apps, and choose
Forget beside your iPhone.

---

## What Scribe cannot do

These are understood engineering constraints. Where a limit is a platform
boundary rather than an omission, that is said.

**No system-audio capture on iOS.** iOS gives an app its own audio and the
microphone, and nothing else. There is no API — public or private, entitlement
or not — that lets one app record what another is playing. This is a sandbox
boundary, not a permission you can grant, which is why Scribe on the iPhone
shows a permanent explanation rather than a disabled switch: a greyed-out
"System Audio" toggle would imply you are one grant away from something you can
never have. On a call, the far end reaches the recording through the room. Use
speakerphone, or record on the Mac.

**Speaker attribution needs headphones.** Covered in full under [Who said
what](#who-said-what). Through speakers the microphone also hears the far end,
so both sides come back saying the same words and the labels become actively
misleading. Scribe measures the overlap and warns you when it has happened.
**The second listening** can remove much of the echo afterwards, but headphones are better.

**Urdu and Hindi cannot be told apart acoustically.** They are largely the same
spoken language written in two scripts. No acoustic model can separate them, and
one that appears to is reflecting its training data — whisper's own confidence
was tested for this and preferred Hindi on every clip including genuinely Urdu
ones. Scribe decides the register from marker words in the text and falls back
to your script preference when the evidence is balanced, flagging the segment as
ambiguous when it had to guess.

**Urdu on the screen cannot be read at all.** macOS has no Urdu text recogniser.
It has an Arabic one, and offering that would be worse than offering nothing:
Arabic recognition targets Naskh, and Urdu is written in Nastaliq, which is a
different calligraphic tradition rather than a different font of the same one.
The measured behaviour is the best failure available — a screenful of Nastaliq
comes back **empty**, and nothing is invented in its place. English and Hindi in
Devanagari are read normally. The one place this leaks is a short piece of Urdu
inside an otherwise-English line: the line as a whole reads as good English, so
a few stray characters survive where the Urdu was, and no confidence threshold
removes them without removing the English too. Scribe says all of this in
Settings → Screen rather than leaving it to be discovered. Spoken Urdu is
unaffected and is transcribed as usual.

**The iPhone cannot read the screen.** Watching another app's screen on iOS
means a Broadcast Upload Extension: a separate process you start from Control
Centre rather than from Scribe, running under roughly a 50 MB memory ceiling,
and needing a fourth app identifier from a free Apple ID whose three-per-device
budget already goes to the phone app, the watch app and the complication. That
is a different feature with different trade-offs rather than the same one
ported, so it is not there.

**A conferencing app's mute is usually not observable from outside it.**
Measured here rather than assumed. Everything built on WebRTC — Google Meet,
Teams on the web, and every browser-based call — mutes by setting
`track.enabled = false`, which keeps the stream open and discards the samples
inside the process. Four mute/unmute cycles over three minutes produced not one
observable change; joining and leaving the call were both perfectly visible.
Native apps that close the input device on mute are a different matter, and Zoom
is one of them. So the **Follow the meeting's mute** setting is off by default
and states that it applies to some of your apps and not others. Teams' desktop
app is Electron and therefore almost certainly behaves like the browser, but
that one is inferred rather than measured. A manual mute in Scribe is the honest
answer and always works.

Automatic *stopping* is unaffected by this. Leaving a call is observable, and
that is the signal it uses.

**Nothing syncs through iCloud.** Syncing an app's own documents requires an
entitlement that comes with the paid Apple Developer Program, and Scribe is free. A
paired iPhone and Mac exchange recordings and results directly over your own Wi-Fi
instead, while Scribe is open on both. A recording made on the Mac is brought to the
iPhone by importing it, on request.

**The iPhone and Watch apps stop working after seven days.** A free Apple ID's
provisioning profile expires after seven days, and the app gives no warning
before it does. Re-running the install script renews it, and the automatic job
does that twice a week. A paid membership would make this a year. Scribe stays free.

**iOS will not let Scribe start recording from the background.** Verified on
device. This is why Watch Standby exists, why Siri's start intent brings the app
forward when standby is not armed, and why the watch has a Stop Waiting button
but none to begin it.

**No live transcription on the iPhone.** iOS refuses the GPU to a backgrounded
app, so a live whisper pass could not survive the screen locking — which is the
normal state of a phone on a table during a meeting. Transcription runs as a
foreground pass after the recording instead, where it is allowed the GPU.

**No meeting detection on the iPhone.** iOS does not publish what other apps are
doing with the microphone, and gives an app no way to keep watching in the
background even if it did. Calendar naming is the counterpart that does work
there.

**It is not perfect.** On test meetings 4 words in 100 came out different. It is worst where two
people talk at once, in a noisy room, and in fast Urdu. Real meetings are harder than tests. Listen
to a line before you rely on a name or a number in it.

**The second listening needs memory and time.** It takes up to about 3 GB while it works, and the
model that reads meetings about 8 to 12 GB. Scribe never runs the two at the same time. On a Mac
with 16 GB, reading goes on in the background and other large apps may slow down.

**Other languages.** Anything that is not English, Urdu or Hindi is written by the ordinary
Whisper model, without the second ear, because that one would turn it into Hindi.

**Telling people apart is not perfect.** The second listening separates voices by how they sound.
Two people who sound alike, or who talk at once, can be taken for one. Before that, everyone on the far end of a call is one *Others*, because the meeting
software summed them into one stream before Scribe saw it.

---

## Troubleshooting

**The Mac says a permission is missing, or the system-audio meter never moves.**
Open Settings → Permissions and press Check Again. macOS only re-reads a changed
grant when the app is relaunched, so if you have just granted something, quit
and reopen Scribe. Under **For a fault report** on that page, "Listening to the call: Yes" with no
pieces of sound from the call means that Screen & System Audio Recording is missing, even though
nothing was denied out loud.

**"Unable to Verify App" on the iPhone or Watch.** The seven-day profile has
expired. Connect the phone, unlock it, and run `Scripts/ios-install.sh` from the
Mac. If this keeps happening, install the automatic job. If only the *watch* app is
affected, put the watch on its charger near the Mac and run the script again —
the phone app is already fine and does not need it.

**The phone installs but will not launch after a new certificate.** Trust the
developer once by hand: Settings → General → VPN & Device Management →
Developer App → Trust. One time per certificate.

**The Mac's list of meetings says "Loading Recordings…" for a long time.**
Reading the folder is one file read per recording, and if your recordings are
iCloud placeholders on a volume under pressure, that has been measured in
minutes rather than milliseconds. Scribe distinguishes this state from "you have
no recordings" deliberately, so a slow disk never tells you your meetings are
gone. Wait, or free up space.

**Scribe warns about disk space, or pauses a recording.** It pauses rather than
failing, and it resumes when you have freed space and press Resume. If space is
still low, it says so and stays paused. Always Listening will not open a new
conversation below 5 GB free.

**macOS asks for screen recording permission again after you install a new
build.** The grant is held against the app bundle, and installing over Scribe
replaces that bundle, so macOS treats it as an app it has not seen. Grant it
again. macOS only puts the prompt up once, so if no prompt appears, open Privacy
& Security → Screen & System Audio Recording and switch Scribe on there;
Settings → Screen shows the current state and has a link straight to the pane.

**Hindi on the screen is missing at first, and Scribe says the recogniser is
still being prepared.** The recognition level that knows Devanagari needs a
one-time, machine-wide build before macOS will use it, and until that finishes
every attempt to use it fails after 15 to 30 seconds. Rather than make your
first slide wait for that, Scribe settles the question in the background and
reads with the fast recogniser meanwhile — which knows English and five other
Latin-script languages, and not Devanagari. The build completes once per Mac,
usually inside the first half-minute, and Hindi is read from then on. Nothing
needs doing except waiting.

**Scribe says there is no window to read text from.** The application it was
pointed at has no window on screen large enough to hold text — a call that has
not started, a conferencing app sitting in the menu bar. Scribe looks for a
titled, on-screen window of at least 400 × 300 points and takes the largest one.
Start the call, or name a specific application under Settings → Screen.

**A recording looks shorter than the meeting, or has a hole in it.** Check the
detail screen. An iPhone interruption — a phone call, Siri, another app taking
the input — is recorded with its time and its cause. A microphone gap, from a
mute or a disconnected device, is recorded separately and notes that the system
audio kept recording throughout. If the recording ended while interrupted, the
gap runs to the end and says so.

**Scribe crashed, or the Mac lost power, mid-recording.** On the next launch a
banner offers to recover the interrupted recordings and shows roughly how much
audio there is. You lose at most the segment that was open at the time — five
minutes on the Mac, two on the iPhone, by default. Dismissing the banner does
not delete anything.

**Recover finished and no audio came back.** A banner names each recording
it could not rescue and gives the reason. Where it says the segments were still
being written and never received their audio index, that is the end of it: the
sound is in the files and nothing remains that tells macOS how to read it. Where
it says the audio a segment listed turned out to be missing, the outcome is the
same but the cause is a write cut off partway. Either way nothing was deleted.
**Reveal in Finder** shows you what is still there, **Try Again** is worth one
attempt after a macOS update, and **Discard** moves the folder to the Trash, so
the decision is reversible until you empty it. Scribe stops offering to recover
these, and remembers that across relaunches, but the banner stays until you pick
one of the three.

**The watch shows "No contact", or a dimmed timer.** The phone has not spoken
recently. The caption tells you whether it is out of range or merely quiet: out
of range is solved by walking back to the phone, quiet is solved by looking at
it. The buttons still work if the link returns.

**Record on the watch does nothing, or reports a failure.** The phone was closed
and iOS refused to switch the microphone on. Open Scribe on the phone, or turn
on Watch Standby there so the wrist works next time. The phone also posts a
notification that opens straight to the record screen.

**Siri hears "Subscribe".** Make a Shortcut with your own phrase. "Start
meeting" works well and does not mention the app at all. The Listen tab has a
button that opens Shortcuts.

**A transcript came back in Latin letters instead of Nastaliq or Devanagari.**
During a live Mac recording this is normal for a second or so — Apple's
romanized text appears first and whisper replaces it in place. If it persists,
either no whisper model is installed or the engine is set to Apple only; check
Settings → Transcription. You can re-transcribe the recording afterwards, and
the audio is unchanged either way.

**The transcript is missing your own voice, or everyone else's.** The
transcription source was set to a single capture path. Set it back to the mix
and re-transcribe. If several recordings are affected, Settings →
Intelligence → Older meetings offers to repair them all at once, keeping the old transcripts as files beside
the recordings.

**Speaker labels look wrong — both sides saying the same thing.** The microphone
heard your speakers. Scribe flags this on the recording and tells any ChatGPT
hand-off to distrust the labels. Wear headphones for future recordings.

**ChatGPT opened with the prompt but no transcript.** The transcript was too
long for a link and is on your clipboard, whole. The message says where to
paste. Nothing was shortened. If chatgpt.com ever stops pre-filling from the
link, Settings → ChatGPT → Advanced offers the alternative query parameter
without needing a new build.

---

## Maintenance

**Twice a week, automated.** The job that renews the iPhone and Watch apps runs on
Sundays and Wednesdays at 10:00 if you installed it. It needs the phone reachable at that moment, and it
notifies you when it fails rather than failing quietly.

**Automatic, ongoing.** Always Listening deletes its own recordings after the
retention window. The search index updates incrementally — only sessions whose
transcripts or screen text have actually changed are re-read — and prunes
entries for deleted recordings. The disk guard polls free space every 30
seconds and pauses a recording before the volume fills. Crash recovery scans at
launch.

**Occasionally, by you.** Delete recordings you do not need; nothing else
reclaims space from recordings you made yourself. Keep an eye on free space if
you use Always Listening. Apple's speech assets — around 3 GB after the
multilingual install — are managed by macOS, not by Scribe, and removing unused
locales is left to your discretion.

**Nothing to do.** There is no cache to clear, no database to compact, no
account to renew, no subscription to manage. Losing the search index is
harmless: it rebuilds from the recordings themselves.

---

*Scribe's behaviour is checked by more than 900 automated tests, and by end-to-end
scripts that drive the real signed app, play real audio through it, and draw their
conclusions from the files that land on disk rather than from the app's own report of
success. Every number here is one that was measured; where a behaviour is inferred rather
than measured, the text says so.*
