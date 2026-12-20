# Midas reference

The short start is the [README](../README.md). This page keeps the rest: first launch, building,
settings, signing, how the code is laid out, and the limits.

## Download and first launch

The latest disk image is on
[GitHub Releases](https://github.com/wu-yifan-design/midas-agent/releases/latest).
Open it and drag Midas to Applications. It needs macOS 14 or later.

Homebrew can install the same disk image from this repository:

```bash
brew tap wu-yifan-design/midas-agent https://github.com/wu-yifan-design/midas-agent
brew install --cask wu-yifan-design/midas-agent/midas
```

The tap URL is required because this repository is not named `homebrew-midas-agent`.
Homebrew 6 and later ask you to trust a personal tap; the fully qualified install trusts only this cask.

That disk image is ad-hoc signed and not notarized. Homebrew leaves `com.apple.quarantine` on
`Midas.app`. If Gatekeeper says the app cannot be opened, open **System Settings → Privacy & Security**
and choose **Open Anyway**. macOS may ask for an administrator password. Or run:

```bash
xattr -cr /Applications/Midas.app
```

The 0.2 source build starts with Accessibility. If no key is configured, **Set up…** opens
model settings. You can skip the key for local shortcuts and literal text alerts. The first
hold asks for microphone and speech access. After granting access, hold again to speak.
Only a foreground task needing an image can request Screen Recording. You may need to restart
Midas after granting it. Reopen all permissions from the menu-bar spark → **Setup…**.
The 0.1.1 download shows all these options on first launch.

## Build from source

Needs Xcode, or the Xcode command-line tools.

```bash
./build.sh
open build/Midas.app
```

`./build.sh` also writes `build/Midas-0.2.0.dmg`, a disk image with the app and an Applications
shortcut. On a Mac it signs with a self-signed "Midas Local Signing" certificate, created on first
run, so permission grants survive rebuilds. `CI=true` (set by GitHub Actions) or `MIDAS_ADHOC=1`
signs ad-hoc instead: no login keychain and no `tccutil reset`. `MIDAS_SKIP_TCC_RESET=1` keeps the
local certificate but skips that reset.

```bash
swift test
```

`swift test` checks the provider list, pasted keys, per-provider key lookup, model ids, and the
OpenAI and Gemini translation. It does not launch the app. GitHub Actions runs `swift test` and
`bash ./build.sh` on macOS for every push to `main` and every pull request. The workflows call
`bash` so a missing executable bit does not stop the job. The published disk image from the release
workflow is ad-hoc signed. That job does not apply a Developer ID and does not notarize.

## Use

| Action | Keys |
| --- | --- |
| Point + talk | Hold `⌃⌥Space`, hover the window, speak, release |
| Type a command | Tap `⌃⌥Space` or press `⌃⌥T`. Type in the notch, then press Return. Esc cancels. |
| Answer a prompt | Click a button, press `Return` or its number, or hold `⌃⌥Space` and say it |
| Type an answer to a question | Tap `⌃⌥Space` or press `⌃⌥T`. Esc returns to the choices. |
| Skip a prompt / stop a running command | `Esc`, or the stop button on the window's notch |
| Stop everything, auto-pilots included | Menu-bar icon → **Stop Everything** |

**Prompts.** When Midas needs something from you, a card appears over the window. It never takes
keyboard focus from the app being driven.

- *Permission:* before a risky action it offers **Allow once**, **Always allow this in <app>** and
  **Skip**. "Always" is remembered per app and per kind of action (for example, delete in Finder),
  is never offered for anything involving money, and can be cleared from the menu.
- *Questions:* when a command is ambiguous in a way that matters, the model asks one short question,
  usually with numbered choices.

**Context.** Each window has its own conversation. It lasts five minutes after that window's last
command, so "no, the other one" works even after you have been to another window and back. Midas
remembers up to six windows; a conversation that grows past 30 messages starts over.

**Stop.** While Midas works on a window, a black notch hangs from the middle of that window's top
edge, showing what Midas is doing, with a stop button. Clicking it, or pressing `Esc`, ends the
command at once.

**Local commands in 0.2.** Try “left half”, “scroll down”, “把这个窗口放左边” or “往下滚一点”.
Window moves and scrolling give a brief flash. No API key is needed. Tap the shortcut to avoid
speech recognition altogether.

**Auto-pilot in 0.2.** Ask for a sustained task on a window. Check the goal and the button
on the confirmation card. Choose **Not now** to decline, or approve the proposed mode.

- **Watch on this Mac** matches “Notify me when ‘Build failed’ appears” or “等出现「构建失败」提醒我”.
  The card shows the literal phrase. After approval, the first case-insensitive match in a
  readable label or value ends the watch, even if the text is already present. No screenshots
  or model requests. Text split across controls, clipped by the outline limit or drawn on a
  canvas may not match. “Stop watching” or “停止监控” stops it locally.
- **Watch only** suits “Watch this build and tell me why it fails.” Midas can inspect the window,
  read text and request screenshots. It cannot click, type, switch apps or ask follow-up questions
  during the watch. You can give another command while it checks.
- **Watch & act** suits “Mark new messages as read.” Midas can operate the window.
  Keyboard and mouse actions may briefly switch apps. Risky actions still use the usual
  confirmation settings. Answer a background prompt by clicking.

When a watch finishes or needs attention, a dot appears on the menu-bar spark.
Open the menu to clear the dot and read the result in **Recent**. Hover over the entry for
the goal and more detail. Stopping a watch yourself leaves the dot off.

During a session:

- The window gets a gold edge whose glow fades into the window as a fine dither and pulses slowly,
  and an **Auto-pilot** notch. The pulse deepens and speeds up while it acts. Rest the pointer on the notch to see the task and how long
  it has run. Its stop button ends it; so does saying "stop auto-pilot" to that
  window.
- It checks once after approval, then listens for accessibility changes and coalesces bursts.
  Periodic checks cover apps that omit events. Model watches compare the accessibility outline.
  It spaces checks out when there is nothing to do. A failed read can be retried.
  A check interrupted after an action is never automatically replayed.
  Changes drawn only on a canvas may be missed. If the outline stays unreadable, the watch stops.
- It stops itself after 30 minutes or 40 model requests (including retries), whichever comes first, when the goal is met,
  or when its window closes. Up to three windows can be on auto-pilot at once.
- Only one task can operate the Mac at a time.

**Voice.** On macOS 26 and later Midas uses Apple's newer on-device speech engine when this Mac
supports it, and otherwise Apple's on-device dictation engine. Both keep audio on the Mac. The
first launch may download a language model; until that finishes, and on older systems, the classic
recognizer is used. Setup shows which one is active.
Midas also tells the recognizer which words are on screen (button, menu and app names).
To force the classic engine: `defaults write com.midas.prototype classicSpeech -bool YES`.

## Other features

- **Enforced safety.** Code, not the model, decides when to ask. Clicking or choosing anything
  labelled delete, send, pay, quit and similar, destructive shortcuts, and Return in messaging apps
  all pause for `Return` / `Esc`. Password fields are never filled. Apps on the excluded list
  (password managers and terminals by default) are refused outright.
- **Activity log.** Every command, each action taken and the outcome go to
  `~/Library/Logs/Midas/activity.jsonl`. It stays on the Mac.
- **Screenshot fallback.** When a window exposes almost no controls (canvas apps, some web apps),
  the model gets a screenshot and can click by coordinates. Needs Screen Recording.
- **Instant window commands.** "Left half", "fill the screen", "center", "minimize", "scroll down"
  run locally with no model call.
- **Change-only updates and self-check.** After each action the model receives only what changed.
  "No visible change" tells it the action did not work, so it tries another way.
- **Follow-ups.** A second command on the same window continues that window's conversation.
- **Setup window, settings and recent commands** in the menu. Settings cover the hotkey, speech
  language, excluded apps, the confirmation switch, and the model connection: a provider, its key,
  and a model chosen from the list the provider returns.

## Settings

Menu-bar icon → **Settings…**

- **Hotkey:** one of five presets for hold-to-talk.
- **Speech language:** a locale id such as `en-US` or `zh-CN`; empty uses the system language.
- **Excluded apps:** comma-separated app names Midas will not touch.
- **Risky actions:** turn the confirmation step off (not recommended).
- **Provider:** Anthropic (the default), OpenAI, Google Gemini, OpenRouter, DeepSeek, Kimi,
  Kimi (China), Zhipu GLM, MiniMax, or a custom endpoint. Choosing one fills in its address.
  **Get a key…** opens that provider's key page. Anthropic and the compatible presets use the
  Anthropic Messages API. OpenAI is Chat Completions at `api.openai.com`. Google Gemini is Google's
  own `generateContent` API. Tool calls and screenshots are translated for those two. Custom stays
  an Anthropic Messages address, such as a LiteLLM proxy.
- **API key:** pasted here and stored in the Keychain for the provider you are editing. Switching
  provider does not reuse another provider's key. Leave the field empty to keep that provider's saved
  key. A key saved before providers had separate items still loads for the provider it belonged to.
  Surrounding quotes and a leading `Bearer` are removed; the key itself is unchanged.
  The variable that wins depends on the provider in use: `OPENAI_API_KEY` for OpenAI,
  `GEMINI_API_KEY` then `GOOGLE_API_KEY` for Gemini, and `ANTHROPIC_API_KEY` for Anthropic and
  the Anthropic-compatible presets, including Custom. A blank variable falls back to that
  provider's saved key. One provider's variable is not sent to another.
- **Model:** type an id, or **Fetch models** and pick from the searchable list the provider returns.
  The id saved is the one that list uses. OpenRouter's Messages list spells its auto router as
  `anthropic/openrouter/auto[1m]`, and choosing OpenRouter rewrites the shorter `openrouter/auto`
  hint to that id once the list is fetched. **Test** checks the key and that the chosen model is on
  that list. OpenRouter's model list is public, so its key is also checked with
  `GET https://openrouter.ai/api/v1/key`. The default model is `claude-haiku-5-5`.
  `MIDAS_MODEL` wins when it is set.
- **Base URL:** filled in by the provider. Editable only for a custom endpoint. A pasted address may
  include `/v1` or `/v1/messages`; Midas strips those. OpenAI's preset address includes `/v1`; the
  saved root is what remains, and requests go to `/v1/chat/completions`. Gemini's `/v1beta` is kept.
  `MIDAS_BASE_URL` wins when it is set.

Step limit and outline size are in `Sources/Midas/Config.swift`.

## Measuring quality

- `eval/commands.md` is a starter set of 30 commands with a pass column. Swap in your users' apps.
- `python3 eval/summarize.py` reads the activity log and prints outcomes, timings and per-app rates.

## App icon

`Resources/AppIcon.icns` is drawn by `python3 tools/make_icon.py [touch|serif|bust|brand|…]`
(needs Pillow and numpy). Rerun it with another name to switch symbols, then rebuild.

## Signing on your own Mac

The disk image published from this repository is ad-hoc signed and not notarized. `build.sh` can
still select a Developer ID that is already in your login keychain:

```bash
MIDAS_SIGN_ID="Developer ID Application: Your Name (TEAMID)" ./build.sh
```

This signs with a stable identity and the hardened runtime, and prints the notarization commands.
A stable signature is what lets permissions survive updates and lets an administrator pre-approve
Accessibility with a device-management privacy profile. The release workflow does not set
`MIDAS_SIGN_ID` and does not notarize.

## How it works

| File | Role |
| --- | --- |
| `App.swift`, `AppDelegate.swift` | Menu-bar app and the listen → run → finish state machine |
| `HotKey.swift` | Global hold/release hotkeys (Carbon, no permission needed) |
| `Accessibility.swift` | Finds the window under the cursor, outlines its controls, executes actions |
| `Agent.swift` | Tool-use loop: outline + command in, tool calls out |
| `Safety.swift` | Which actions need confirmation, which apps are off limits |
| `LocalCommand.swift` | Hotkey gestures, local window commands and literal text alerts |
| `WindowActivity.swift` | Per-window Accessibility notifications and polling fallback |
| `Capture.swift` | Window screenshots for the vision fallback |
| `Speech.swift` | Push-to-talk transcription, on-device when available |
| `Overlay.swift`, `SetupWindow.swift` | Gold frame around the target window; first-run checklist |
| `SettingsWindow.swift`, `Sources/MidasCore/` | Settings, and the provider presets, key cleanup, and OpenAI/Gemini translation |
| `Brand.swift` | Brand colours, heading type, the spark, and the art in `Resources/Brand` |
| `Gold.swift` | The metallic gold palette shared by all of the above |
| `Wave.swift` | The dithered golden wave sent out from the notch when a command is locked in |
| `PromptPanel.swift` | The card for permission requests and the model's questions |
| `Notch.swift` | The notch on a window's top edge: status text and the stop button |
| `AutopilotFrame.swift` | The gold line and pulsing dither glow around a window on auto-pilot |
| `Autopilot.swift` | Runs auto-pilots and keeps their notches and frames on their windows |
| `ModernSpeech.swift` | Apple's newer on-device speech engine (macOS 26+) |
| `ActivityLog.swift`, `Config.swift` | Local log; settings, key lookup |

Paths above are under `Sources/Midas/` unless noted.

## Known limits

- **Permissions are tied to the signature.** `build.sh` on your Mac signs with a self-signed
  "Midas Local Signing" certificate that it creates in your login keychain on first run, so grants
  survive rebuilds on this Mac. The first build with it clears the old grants; grant them once more
  in Setup. The first signing asks for your login password: choose Always Allow. A disk image from
  GitHub Releases is ad-hoc signed, so replacing it, or building on another Mac, counts as a
  different app and macOS asks for the permissions again.
- **Confirmation has blind spots.** It keys off labels and known shortcuts. A coordinate click on an
  unlabelled canvas button, or Return in a web-based chat inside a browser, is not caught.
- **Auto-pilot needs readable controls.** It notices change through the window's accessibility
  outline, so it is blind on canvas apps that expose none. A window that changes constantly (a clock,
  a live chart) uses up the 40 model calls sooner.
- **Auto-pilot and follow-ups are separate.** Once a window is on auto-pilot, a new command to that
  window starts its own conversation rather than sharing the auto-pilot's.
- **Responses are not streamed.** Each step waits for the model's full reply.
- **The microphone is not kept warm**, by choice: an always-on mic shows the recording indicator
  permanently. The first syllable can be clipped if you speak the instant you press.
- **Web text fields** sometimes ignore `set_value`; the model is told to click and type instead.
- **Privacy:** for model tasks, the pointed window's visible text, and a screenshot when the fallback is used, are
  sent to the model provider chosen in Settings. Anthropic is the default until
  you pick another.

## Website

`website/` is the launch page: a static site with an interactive hero and a demo of the four steps.
See `website/README.md`.

## Contributing and licence

Issues and pull requests are welcome. `swift test` is the check that does not need the app, and CI
runs it together with `bash ./build.sh` on a Mac. A change that touches behaviour still needs the rows of
`eval/commands.md` that it affects, run on a Mac. See `CONTRIBUTING.md`, and `CLAUDE.md` for how the
code is laid out and the safety rules that must keep holding. To report a vulnerability, see
`SECURITY.md`.

Midas is released under the MIT licence (`LICENSE`). The bundled fonts, Cormorant Upright and Inter,
are under the SIL Open Font License (texts in `Resources/Brand/Fonts`).
