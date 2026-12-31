# How Scribe looks and behaves

Written 31 December 2026, from Apple's Human Interface Guidelines and WWDC25/26 design sessions, Nielsen Norman Group's
published findings, the 2026 Apple Design Award citations, and reviews of rival meeting apps. Every rule here is one a
screen can be checked against.

## The idea

**The meeting is the content. Everything else is glass.** Controls float on glass at the edges, and what people read sits on a
quiet, solid page. A screen has one job, one main button, and one place where light is allowed to be beautiful.

## What the research changed

| Finding | What Scribe does because of it |
|---|---|
| Apple: glass is for controls and navigation, never for content, never on top of other glass | The sidebar and toolbar are system glass. Meetings, findings and transcripts are on solid pages |
| Apple: keep controls away from a Mac window's bottom edge, because windows get pushed off screen | Recording controls are in the toolbar at the top, not in a floating bar at the bottom |
| NN/g: people almost never click citations, but their presence makes them trust an answer more | The words that prove a finding are printed under it, always. Nothing has to be opened to check |
| NN/g and UserTesting: an unlabelled icon is guessed right 34–60% of the time, a labelled one 88% | Every action has words. Only play, pause and close may stand alone, and they have a tooltip |
| NN/g on iOS 26: controls that move, shrink or vanish cost people their habits | A control stays in the same place in every state. It is dimmed when it cannot be used, with the reason |
| Rivals' reviews: loved for calm and a single focus; faulted for no replay, garbled numbers and "Speaker A" | Replay is on every line, numbers in doubt are asked about first, and people are named once |
| Award juries praise "easy to scan", easy onboarding, legibility and access settings, not decoration | Those come first. Beauty is spacing, type and light |

## Glass

1. Use what the system gives: sidebar, toolbar, sheets, menus, popovers. No custom background behind any of them.
2. Custom glass is `ScribeGlass` only, for a control that floats over content. Neighbours share one `GlassEffectContainer`.
3. The regular kind, never clear. Clear is for photographs and film.
4. Tint only the one main action, and only its background.
5. Before macOS 26 the same component is a system material with a hairline edge.
6. Reduce Transparency, Increase Contrast and Reduce Motion are followed. Custom parts check them; system parts already do.

## Colour

There is none, except in one place. Every tone comes from the logo: a tile of porcelain that shades to cool silver, a
ribbon of satin graphite, and bars of warm grey. The mean difference between the red, green and blue of a pixel in it is
under 3 of 255.

| Tone | Light | Dark | For |
|---|---|---|---|
| Ground | porcelain, to cool silver | **Eigengrau #16161D** | What everything sits on |
| Page | nearly white, frosted | lifted Eigengrau, frosted | What is read |
| Ink | **Eigengrau #16161D** | porcelain | Words, and anything that is on |
| Quiet | graphite | silver | Dates, names, proof |
| Silver | the bars | the bars | Shapes. Never words |

**Eigengrau** is what people see with their eyes closed. It is every dark in Scribe, in both modes and on all three devices.
Nothing is black.

**What matters is told by weight, by filling and by shape.** On is full and off is empty. Done has a tick. Late says "2 days
late" and is the darkest line among quieter ones. Unclear words have dots under them, and unclear time on the strip has a
dashed edge. Each person in a meeting has a mark of their own. Words that can be pressed are underlined. So nothing is lost
to somebody who does not see hues, or on a screen in the sun.

**The one place: light split by glass.** Around what the model on this Mac wrote, and around the places where it can be asked,
the edge of the glass splits the light, the way a real edge does: the same line three times, each bent a little further, with
white where the light meets it and silver between. It is the only colour on any screen, so it needs no explaining. It moves
only while the model is really at work, and not at all with Reduce Motion.

**Behind everything** is the ribbon of the logo, very large and out of focus. Glass is only glass when there is something
behind it to bend. It comes forward while Scribe is listening.

Two tests keep it so: one works out that nothing in the palette has a hue and that every dark is #16161D, and one reads the
source of all three apps and fails if a screen asks for a colour by name.

## Type

San Francisco for everything the app says. New York, the system's serif, for the two things that read like writing: the headline
of a screen and a meeting's brief. Noto Nastaliq for Urdu, Kohinoor for Hindi, with their own leading.

| Use | Size / line |
|---|---|
| Screen headline (serif) | 28 / 34 semibold |
| Brief (serif) | 17 / 26 |
| Section title | 13 / 18 semibold |
| A finding, a line of transcript | 14 / 21 |
| Proof, dates, people | 12 / 17 secondary |
| Smallest allowed | 11 |

Text up to 17 points keeps at least 4.5:1 against its background, in both appearances. Reading columns stop at 680 points wide.

## Space and shape

- Steps of 4: 4, 8, 12, 16, 24, 32, 48. Inside a card 20. Between cards 16. Page margin 32.
- Corners are concentric: a card is 18, what sits inside it is 18 minus the gap. Buttons are capsules when large.
- Every target is at least 28 by 28 points, with 12 around it.
- Group with space first, a hairline second, a box last.

## Words

- Buttons are verbs in title case: "Add Reminder". Everything else is in sentence case.
- Say what is happening: "Reading part 2 of 4", never "Processing".
- An error says what happened and what to do, beside the thing it is about. No "oops".
- Scribe never says "I think" or "we". It says "Written on this Mac. Check anything important."
- An empty screen says what will be here and has the button that starts it.
- Never blank: "No date was said", "Nobody took this on".

## Behaviour

| Wait | Response |
|---|---|
| under 0.1 s | Just happens |
| over 1 s | Says it is working |
| over 10 s | Percent, what it is doing, and Stop |

- One main button per screen.
- At most two levels: what matters, then "Show 2 more".
- Anything that can be undone happens at once with Undo. Anything that cannot asks first, and names what will be lost.
- No automatic sound, no timed messages, no movement that nobody asked for. Reduce Motion turns slides into fades.
- Everything works from the keyboard, and every command is in the menu bar.
- Interruptions match importance: a line on the page, then a banner, and an alert only for loss.

## Screens

| Screen | Its one job | Main button |
|---|---|---|
| Today | What needs me now | Record |
| Meetings | What happened in this one | Understand This Meeting, until it has been |
| Promises | Who owes what | — |
| Ask | Answer one question, with proof | Ask |
| Live | Is it recording, and what was just said | Stop |
| Settings | Change one thing | — |

## How it is checked

Every screen is drawn from invented meetings in light, dark, Increase Contrast and Reduce Transparency, at the smallest and
largest window, and looked at against this page before it is called done.

## Sources

Apple: [Materials](https://developer.apple.com/design/human-interface-guidelines/materials),
[Color](https://developer.apple.com/design/human-interface-guidelines/color),
[Typography](https://developer.apple.com/design/human-interface-guidelines/typography),
[Layout](https://developer.apple.com/design/human-interface-guidelines/layout),
[Sidebars](https://developer.apple.com/design/human-interface-guidelines/sidebars),
[Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars),
[Buttons](https://developer.apple.com/design/human-interface-guidelines/buttons),
[Generative AI](https://developer.apple.com/design/human-interface-guidelines/generative-ai),
[Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility),
[Motion](https://developer.apple.com/design/human-interface-guidelines/motion),
[Writing](https://developer.apple.com/design/human-interface-guidelines/writing),
[Meet Liquid Glass](https://developer.apple.com/videos/play/wwdc2025/219/),
[Get to know the new design system](https://developer.apple.com/videos/play/wwdc2025/356/),
[Build a SwiftUI app with the new design](https://developer.apple.com/videos/play/wwdc2025/323/),
[Modernize your AppKit app](https://developer.apple.com/videos/play/wwdc2026/289/),
[Design Awards 2026](https://developer.apple.com/design/awards/).
Usability: NN/g on [Liquid Glass](https://www.nngroup.com/articles/liquid-glass/),
[explainable AI](https://www.nngroup.com/articles/explainable-ai/), [icons](https://www.nngroup.com/articles/icon-usability/),
[empty states](https://www.nngroup.com/articles/empty-state-interface-design/),
[response times](https://www.nngroup.com/articles/response-times-3-important-limits/),
[progressive disclosure](https://www.nngroup.com/articles/progressive-disclosure/),
[ten heuristics](https://www.nngroup.com/articles/ten-usability-heuristics/);
[UserTesting on icons](https://www.usertesting.com/blog/user-friendly-ui-icons/) (a vendor study);
reviews of Granola by [TheSweetBits](https://thesweetbits.com/tools/granola-ai-review/) and
[Jamie](https://www.meetjamie.ai/en/blog/granola-review) (a competitor, read with care).
