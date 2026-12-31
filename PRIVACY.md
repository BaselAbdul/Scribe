# Privacy

*Scribe 1.0. Last changed on 31 December 2026.*

**In one sentence:** Scribe has no server, so nobody but you can see what it records.

Scribe is made by Basel AbdulMajid ("we" below is one person). It is an app that you run
yourself. We do not receive, store or see your recordings, your transcripts, your name, or
how you use the app.

## What Scribe keeps, and where

All of it is on your own devices.

| What | Where |
|---|---|
| Recordings, transcripts and what was found in them | Mac: `Documents/Scribe`, or the folder you chose. iPhone: Scribe's folder in Files. Watch: only until your iPhone has it |
| Text read from the screen, if you turn that on. Never pictures | With the recording |
| The search index, settings, and what you ticked off | Scribe's own support folder |
| Voice prints of people you named, if you turn that on | Scribe's own support folder, on the Mac |
| The key that pairs your iPhone with your Mac | A file on each that only your own account can read |

If iCloud keeps your Documents folder, Apple keeps a copy of what is in it. That is a
setting of your Mac, not of Scribe.

## What leaves your devices, and when

| What | To whom | When |
|---|---|---|
| The words of a meeting (not the sound) | Claude (Anthropic) or ChatGPT (OpenAI), through your own account | When you share that meeting with one of them. Their privacy policies apply from then on |
| Recordings and results | Your own paired Mac and iPhone, encrypted, over your own Wi-Fi | After you have paired them |
| A reminder | Apple Reminders | When you press Add |
| A file | Wherever you save it | When you save it |

That is the whole list.

## What Scribe fetches

- **Speech models** from huggingface.co, when you press Download. With the engine that
  iPhones start with (*Apple for English, Whisper for the rest*), Scribe also fetches a small
  language detector (78 MB) from the same place, once you have downloaded a Whisper model.
- **Apple's speech recogniser**, which macOS and iOS fetch from Apple.
- **The model that reads meetings**, which you download yourself with Ollama, from
  ollama.com.

As with any download, those sites see your internet address and which file was asked for.
Scribe sends them nothing about you or your meetings.

## What Scribe does not do

No account. No analytics. No advertising. No crash reports sent to us. No selling or
sharing of data. No training of models on what you record. It does not look for updates.

## Other people's data

A recording holds other people's voices and words, and a voice print is personal data about
the person it belongs to. In many places **you** are responsible for having a reason, or
their consent, to keep these. [LEGAL.md](LEGAL.md) says more.

## Seeing and deleting it

It is all in ordinary files that you can open. Deleting a meeting removes the sound, the
words and everything found in it. Turning off *Recognise people I have named* deletes every
voice print. Deleting the folders above removes everything.

## Permissions, and why they are asked for

| Permission | Why |
|---|---|
| Microphone | To hear you |
| Screen & System Audio Recording | To hear the other people on a call, and to read the text on screen if you turn that on |
| Calendar (you turn it on) | To name a recording after the meeting. Only read |
| Reminders | To add one when you ask |
| Local Network | To reach your own iPhone or Mac |
| Notifications | To say that a meeting has been read, or that a recording stopped |

## Children

Scribe is not directed at children, and collects nothing from anybody.

## Changes and questions

Changes to this page are public: they are in the
[history of this file](https://github.com/BaselAbdul/Scribe/commits/main/PRIVACY.md).
Questions: [open an issue](https://github.com/BaselAbdul/Scribe/issues). Please leave
private things out of it, because everybody can read it.
