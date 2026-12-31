# Helping with Scribe

Thank you. Bug reports, corrections to the Urdu and Hindi, and small, focused changes are the
most useful.

**Never put a real recording, transcript or screenshot of a meeting in an issue or a pull
request.** Everything here is public. Invent an example instead.

## Reporting a problem

[Open an issue](https://github.com/BaselAbdul/Scribe/issues/new/choose) with what you did,
what you expected, what happened, your device and its system version.

## Changing the code

```bash
git clone https://github.com/BaselAbdul/Scribe.git
```
```bash
swift build
```
```bash
swift test
```

On a Mac with few processors, use `swift test --no-parallel`.

`Scripts/bundle.sh` makes the real app; see the [README](README.md#build-it-yourself).

- **A test first.** Write one that fails, then make it pass. No test may use the microphone,
  the network, or anybody's recordings.
- **Recording comes first.** Nothing may stop, delay or damage a recording. Only
  `RecordingEngine` and `SessionRecovery` write `session.json`.
- **Nothing leaves the device** unless the person asks for it, each time.
- **Every finding shows its proof.** A model's answer is checked by ordinary code before it
  is shown.
- **Colour means AI.** Everything else is in the colours of the logo. See
  [the design system](docs/design/design-system.md).
- Keep changes small, and say why in the commit message.

What you contribute is licensed under the [MIT licence](LICENSE), and you confirm that you
have the right to give it.
