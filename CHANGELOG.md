# What changed

## 1.0.5, 1 January 2027

- **Mac:** nothing is cut off any more when the window is made small. The list of meetings gets
  narrower, the buttons over a meeting become icons, and so does the sidebar.
- **Mac and iPhone:** an app icon for the dark, with the ribbon in silver. It is used when the
  icons of your Mac or iPhone are set to Dark or Automatic.

## 1.0.4, 1 January 2027

- **Mac:** the settings are a row of glass tabs over the page, and no longer a second list beside
  the sidebar. In a narrow window they show icons, with the name of the chosen one.

## 1.0.3, 1 January 2027

- **Mac:** the sidebar is clear glass, without any colour. Coloured light now means AI and
  nothing else, everywhere in Scribe, on the iPhone too.
- **Mac:** the narrow sidebar has larger icons, in the middle.

## 1.0.2, 1 January 2027

- **Mac:** a click on **Today** opens it. Before, that one row of the sidebar could not be
  clicked at all.
- **Mac:** much faster with a long list of meetings. In our test with 103 meetings, Ask opens in
  85 milliseconds and not 590, and the longest meeting in 75 and not 260. The search is now
  brought up to date in the background, so the window never waits for it.
- **Mac:** a new sidebar. It is a pane of glass that floats over the window, and it can be made
  narrow. The list of meetings is glass too.
- **iPhone:** a search no longer holds up the typing.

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
