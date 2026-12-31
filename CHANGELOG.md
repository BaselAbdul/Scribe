# What changed

## 1.0.1, 1 January 2027

- **Mac:** a meeting can be deleted at the very moment something about it is being saved. Before,
  the delete could fail once in a long while, and the meeting stayed in the list.
- **iPhone and Watch:** renewing really starts their seven days anew. Before, it changed nothing
  until the old seven days were over. The automatic job runs twice a week, so that one missed day
  does no harm. If you installed it before, run `Scripts/ios-install.sh --install-weekly-job`
  once more.

## 1.0.0, 31 December 2026

The first public version.

- Records both sides of a call on the Mac, and the room on iPhone and Apple Watch.
- Writes down English, Urdu and Hindi, mixed as people really speak, with Whisper on the Mac.
- Finds what was decided, who promised what, and what is still open. Every finding has a
  button that plays the moment it came from.
- Today, Promises and Ask, across every meeting.
- The iPhone listens from the Lock Screen, and exchanges recordings and summaries with your
  Mac over your own Wi-Fi.
- The Apple Watch listens by itself, until you stop it or for a time you choose.
- Shares a meeting with Claude or ChatGPT when you ask, and only then.
- A new Mac is told what it still needs, and fetches it with one press.
- No account, no server, no tracking.
