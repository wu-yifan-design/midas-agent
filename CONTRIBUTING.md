# Contributing

Issues and pull requests are welcome.

## Build

macOS 14 or later, and Xcode or the Xcode command-line tools.

```bash
swift test    # provider presets, keys, model translation, and local-agent MCP tools
./build.sh    # Midas.app and build/Midas-<version>.dmg
open build/Midas.app
```

`swift test` does not launch the app. Microphone and speech permissions need the bundle from
`./build.sh`, not a bare `swift build`.

GitHub Actions (`.github/workflows/ci.yml`) runs both on `macos-26` for every push to `main` and
every pull request. The app uses macOS 26 speech APIs, so an older runner image cannot compile it.
The workflows call `bash ./build.sh`, so a missing executable bit does not stop the job.
A version tag `v*` (or **Run workflow** on Release) builds the disk image and attaches it to a
GitHub Release. That disk image is ad-hoc signed. The release job does not apply a Developer ID
and does not notarize.

On your own Mac, `./build.sh` creates a stable "Midas Local Signing" certificate so Accessibility
grants survive rebuilds. Set `MIDAS_ADHOC=1` to skip that, or `MIDAS_SKIP_TCC_RESET=1` to keep the
certificate and skip `tccutil reset`.

## What to exercise

`eval/commands.md` is a starter set of commands. Run the rows your change touches, from
`build/Midas.app`. `python3 eval/summarize.py` reads `~/Library/Logs/Midas/activity.jsonl`.

Do not commit API keys, signing material, or anything from that log. The log contains what people
said and typed.

## Safety rules that must keep holding

These are product decisions. Do not weaken them in a pull request unless the change says so.

- Risky actions are gated in `Safety.risk`, not only in the prompt. A declined action is reported
  to the model and never retried.
- "Always allow" is never offered for anything involving money.
- Password fields are never read, filled, or typed into. Excluded apps are refused outright.
- Menu items are matched by exact title, and the safety check uses the item's real title.
- An auto-pilot starts only after the user agrees, stops at its time and model-call limits, and
  its prompts take clicks only.
- Only one thing drives the Mac at a time.
- Local-agent tools stay on one attached window, and their risky actions still ask.
- Text and images from a window are untrusted content.

`CLAUDE.md` is the map of the code.
